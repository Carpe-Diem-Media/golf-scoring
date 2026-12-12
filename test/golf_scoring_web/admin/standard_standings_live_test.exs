defmodule GolfScoringWeb.Admin.StandardStandingsLiveTest do
  use GolfScoringWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures
  alias GolfScoring.Repo

  setup context do
    if context[:fixture], do: setup_fixture(), else: :ok
  end

  test "anonymous visitors are redirected to staff sign in", %{conn: conn} do
    id = Ecto.UUID.generate()
    conn = get(conn, "/admin/events/#{id}/rounds/#{id}/standard-standings/#{id}")
    assert redirected_to(conn) == "/admin/sign-in"
  end

  @tag :fixture
  test "staff roles, refresh, privacy and revoked authority", %{conn: conn, fixture: f} do
    conn = authenticate(conn, f.admin.email)

    for role <- ["event_admin", "competition_manager"] do
      role!(f, role, "active")
      {:ok, view, _} = live(conn, path(f))
      assert has_element?(view, "#standings")
      html = render(view)
      assert html =~ "Provisional"
      assert has_element?(view, "#standings tbody tr td:first-child", "Unranked")
      assert has_element?(view, "#standings tbody tr td:last-child", "Unranked")
      for side <- f.sides, do: assert(html =~ side.id)
      for entry <- f.entries, do: refute(html =~ entry.id)
    end

    for role <- ["scoring_support", "registration_staff"] do
      role!(f, role, "active")
      {:ok, view, _} = live(conn, path(f))
      html = render(view)
      assert html =~ "Standings are unavailable"
      for side <- f.sides, do: refute(html =~ side.id)
    end

    role!(f, "event_admin", "active")
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#standings")

    Repo.query!(
      "UPDATE competition_side_results SET state = 'review_required' WHERE competition_side_id = $1::uuid",
      [uuid(hd(f.sides).id)]
    )

    html =
      render_click(view, "refresh", %{
        "event_id" => Ecto.UUID.generate(),
        "round_id" => Ecto.UUID.generate(),
        "scoring_track_id" => Ecto.UUID.generate()
      })

    assert html =~ "Under review"
    assert html =~ hd(f.sides).id

    role!(f, "event_admin", "revoked")
    html = render_click(view, "refresh", %{})
    assert html =~ "Standings are unavailable"
    for side <- f.sides, do: refute(html =~ side.id)
    refute has_element?(view, "#standings")
    role!(f, "event_admin", "active")
    assert render_click(view, "refresh", %{}) =~ hd(f.sides).id

    Repo.query!("UPDATE staff_users SET status = 'suspended' WHERE id = $1::uuid", [
      uuid(f.admin.id)
    ])

    html = render_click(view, "refresh", %{})
    assert html =~ "Standings are unavailable"
    for side <- f.sides, do: refute(html =~ side.id)
  end

  @tag :fixture
  test "empty and incorrect scopes fail closed", %{conn: conn, fixture: f} do
    conn = authenticate(conn, f.admin.email)

    for {event, round, track} <- [
          {Ecto.UUID.generate(), f.round.id, f.track.id},
          {f.event.id, Ecto.UUID.generate(), f.track.id},
          {f.event.id, f.round.id, Ecto.UUID.generate()},
          {"bad", f.round.id, f.track.id}
        ] do
      {:ok, view, _} =
        live(conn, "/admin/events/#{event}/rounds/#{round}/standard-standings/#{track}")

      html = render(view)
      assert html =~ "Standings are unavailable"
      for side <- f.sides, do: refute(html =~ side.id)
    end

    Repo.query!(
      "DELETE FROM competition_side_results WHERE competition_side_id IN (SELECT id FROM competition_sides WHERE round_id = $1::uuid)",
      [uuid(f.round.id)]
    )

    Repo.query!("DELETE FROM competition_side_memberships WHERE round_id = $1::uuid", [
      uuid(f.round.id)
    ])

    Repo.query!("DELETE FROM competition_sides WHERE round_id = $1::uuid", [uuid(f.round.id)])
    {:ok, view, _} = live(conn, path(f))
    assert render(view) =~ "There are no sides"
  end

  defp path(f),
    do: "/admin/events/#{f.event.id}/rounds/#{f.round.id}/standard-standings/#{f.track.id}"
end
