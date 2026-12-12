defmodule GolfScoringWeb.Admin.SponsorsLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures
  alias GolfScoring.SideCompetitions
  alias GolfScoring.Sponsorship
  alias GolfScoringWeb.StandingsFixtures, as: Staff

  setup %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    %{conn: Staff.authenticate(conn, f.admin.email), f: f}
  end

  test "event admin registers a sponsor without media", %{conn: conn, f: f} do
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#sponsors-empty")
    view |> form("#new-sponsor", sponsor: %{name: "Valley & Co"}) |> render_submit()
    assert has_element?(view, "#sponsors", "Valley & Co")
    refute has_element?(view, "#sponsors img")
    refute has_element?(view, "#sponsors a", "Open image")
  end

  test "draft, publish and archive placements on each event surface", %{conn: conn, f: f} do
    Fixtures.set_round_state!(f.round, :draft)

    {:ok, c} =
      SideCompetitions.create_side_competition(f.admin, f.event.id, f.round.id, %{
        type: :longest_drive,
        round_hole_ids: [f.start_hole.id]
      })

    {:ok, s} = Sponsorship.create_sponsor(f.admin, f.event.id, %{name: "Valley"})
    {:ok, view, _} = live(conn, path(f))

    for {value, target} <- [
          {"event", :event},
          {"hole:#{f.start_hole.id}", {:round_hole, f.start_hole.id}},
          {"side:#{c.id}", {:side_competition, c.id}}
        ] do
      view |> form("#place-#{s.id}", target: value) |> render_submit()
      assert has_element?(view, "#sponsors li", "Draft")
      assert {:ok, []} = Sponsorship.published_content(f.admin, f.event.id, target)
      view |> element("[phx-click=publish]") |> render_click()
      assert has_element?(view, "#sponsors li", "Published")

      assert {:ok, [%{name: "Valley"}]} =
               Sponsorship.published_content(f.admin, f.event.id, target)

      view |> element("[phx-click=archive_placement]") |> render_click()
      assert {:ok, []} = Sponsorship.published_content(f.admin, f.event.id, target)
      refute has_element?(view, "[phx-click=publish]")
    end

    view |> element("[phx-click=archive_sponsor]") |> render_click()
    assert has_element?(view, "#sponsors", "All placements are hidden")
    refute has_element?(view, "#place-#{s.id}")
  end

  test "plain text and safe links survive edits without trusting supplied markup", %{
    conn: conn,
    f: f
  } do
    {:ok, view, _} = live(conn, path(f))

    for attrs <- [
          %{"description" => "<script>1</script>"},
          %{"destination_url" => "javascript:alert(1)"},
          %{"media_url" => "data:text/html,bad"}
        ] do
      render_submit(view, "create", %{"sponsor" => Map.put(attrs, "name", "Bad")})
      assert has_element?(view, "#sponsors-empty")
    end

    view |> form("#new-sponsor", sponsor: %{name: "Valley"}) |> render_submit()

    html =
      view
      |> form("form[phx-submit=edit]",
        sponsor: %{
          name: "Valley & Co",
          description: "Food & drinks",
          destination_url: "https://example.org",
          media_url: "https://missing.invalid/logo.png"
        }
      )
      |> render_submit()

    assert html =~ "Food &amp; drinks"

    assert has_element?(
             view,
             "#sponsors a[href='https://example.org'][rel='noreferrer noopener'][referrerpolicy='no-referrer']"
           )

    refute has_element?(view, "#sponsors img")

    assert has_element?(
             view,
             "#sponsors a[href='https://missing.invalid/logo.png'][target='_blank'][rel='noreferrer noopener'][referrerpolicy='no-referrer']",
             "Open image"
           )

    assert has_element?(view, "#sponsors h2", "Valley & Co")
  end

  test "a different event cannot supply a sponsor, target or publication", %{conn: conn, f: f} do
    other = Fixtures.setup_submit_fixture!(2)
    {:ok, s} = Sponsorship.create_sponsor(f.admin, f.event.id, %{name: "Home"})
    {:ok, foreign} = Sponsorship.create_sponsor(other.admin, other.event.id, %{name: "Private"})

    {:ok, p} =
      Sponsorship.create_sponsor_placement(other.admin, other.event.id, foreign.id, :event)

    {:ok, view, html} = live(conn, path(f))
    refute html =~ "Private"
    refute html =~ other.start_hole.id

    for {action, params} <- [
          {"place", %{"sponsor_id" => foreign.id, "target" => "event"}},
          {"place", %{"sponsor_id" => s.id, "target" => "hole:#{other.start_hole.id}"}},
          {"publish", %{"id" => p.id}}
        ] do
      assert render_click(view, action, params) =~ "not saved"
    end

    refute has_element?(view, "#sponsors li")
    assert {:ok, []} = Sponsorship.published_content(other.admin, other.event.id, :event)
  end

  test "role loss clears private content and rejects pending actions", %{conn: conn, f: f} do
    {:ok, s} = Sponsorship.create_sponsor(f.admin, f.event.id, %{name: "Private"})
    {:ok, p} = Sponsorship.create_sponsor_placement(f.admin, f.event.id, s.id, :event)
    {:ok, view, _} = live(conn, path(f))
    Staff.role!(f, "event_admin", "revoked")
    refute render_click(view, "publish", %{"id" => p.id}) =~ "Private"
    assert has_element?(view, "#sponsors-unavailable")
    Staff.role!(f, "competition_manager", "active")
    {:ok, denied, html} = live(conn, path(f))
    assert has_element?(denied, "#sponsors-unavailable")
    refute html =~ "Private"
    Staff.role!(f, "event_admin", "active")
    assert {:ok, []} = Sponsorship.published_content(f.admin, f.event.id, :event)
  end

  defp path(f), do: "/admin/events/#{f.event.id}/sponsors"
end
