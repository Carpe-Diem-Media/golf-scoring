defmodule GolfScoringWeb.Leaderboard.LeaderboardLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures
  alias GolfScoring.Competition
  alias GolfScoring.Scoring

  setup context do
    if context[:fixture], do: setup_fixture(:both), else: :ok
  end

  test "the combined leaderboard requires a staff session", %{conn: conn} do
    id = Ecto.UUID.generate()
    conn = get(conn, "/admin/events/#{id}/rounds/#{id}/leaderboard")
    assert redirected_to(conn) == "/admin/sign-in"
  end

  @tag :fixture
  test "both tracks refresh from committed evidence and clear on revocation", %{
    conn: conn,
    fixture: f
  } do
    conn = authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#mystery-pending", "Mystery result pending…")
    assert has_element?(view, "#standard-standings")
    assert has_element?(view, "#mystery-standings")
    html = render(view)
    assert html =~ "Provisional"

    for value <- [
          f.rule.id,
          f.start_hole.id,
          f.mystery.id,
          "mystery_v1",
          "both" | Enum.map(f.entries, & &1.id)
        ] do
      refute html =~ value
    end

    assert has_element?(view, "#mystery-standings tbody td:first-child", "Unranked")

    before = view |> element("#mystery-standings") |> render()
    submit!(f, f.group, f.entries)
    assert has_element?(view, "#standard-standings tbody td:nth-child(4)", "1")
    assert has_element?(view, "#mystery-pending")
    assert before == render(element(view, "#mystery-standings"))
    submit!(f, f.group_b, f.entries_b)
    refute has_element?(view, "#mystery-pending")
    assert has_element?(view, "#mystery-standings tbody td:nth-child(4)", "1")
    refute render(view) =~ f.rule.id

    role!(f, "event_admin", "revoked")
    send(view.pid, {:mystery_reveal_changed, %{round_id: f.round.id}})
    assert render(view) =~ "Standings are unavailable"
    refute has_element?(view, "table")
  end

  @tag :fixture
  test "both staff views follow committed publication and reopen", %{conn: conn, fixture: f} do
    closed = ready_round!(f)
    conn = authenticate(conn, f.admin.email)
    {:ok, both, _} = live(conn, path(f))

    {:ok, standard, _} =
      live(
        conn,
        "/admin/events/#{f.event.id}/rounds/#{f.round.id}/standard-standings/#{f.track.id}"
      )

    assert render(both) =~ "Provisional"
    assert render(standard) =~ "Provisional"
    assert {:ok, final} = Competition.finalize_round(closed, actor: f.admin)
    assert has_element?(both, "#mystery-standings caption", "Official Mystery standings")
    assert has_element?(both, "#standard-standings tbody td:last-child", "Official")
    assert has_element?(standard, "#standings caption", "Official Standard standings")
    assert {:ok, _} = Competition.reopen_round(final, "Check score", actor: f.admin)

    for view <- [both, standard] do
      assert render(view) =~ "Provisional"
      refute render(view) =~ "Official"
    end
  end

  defp submit!(f, group, entries) do
    command = %{
      client_submission_id: Ecto.UUID.generate(),
      playing_group_id: group.id,
      round_hole_id: f.start_hole.id,
      expected_group_score_revision: 0,
      captured_at: DateTime.utc_now(),
      results: Enum.map(entries, &%{round_entry_id: &1.id, outcome: :holed_out, gross_strokes: 3})
    }

    assert {:ok, _} = Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, command)
  end

  @tag :fixture
  test "only active event managers can load the round", %{conn: conn, fixture: f} do
    conn = authenticate(conn, f.admin.email)
    role!(f, "scoring_support", "active")
    {:ok, view, _} = live(conn, path(f))
    assert render(view) =~ "Standings are unavailable"
    refute has_element?(view, "table")
    role!(f, "competition_manager", "active")

    assert render_click(view, "refresh", %{"round_id" => Ecto.UUID.generate()}) =~
             "Mystery result pending…"

    {:ok, other, _} = live(conn, String.replace(path(f), f.event.id, Ecto.UUID.generate()))
    assert render(other) =~ "Standings are unavailable"
    refute has_element?(other, "table")
  end

  defp path(f), do: "/admin/events/#{f.event.id}/rounds/#{f.round.id}/leaderboard"
end
