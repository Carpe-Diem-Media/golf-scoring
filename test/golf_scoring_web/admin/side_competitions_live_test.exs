defmodule GolfScoringWeb.Admin.SideCompetitionsLiveTest do
  use GolfScoringWeb.ConnCase, async: false

  test "prizegiving requires a staff session", %{conn: conn} do
    id = Ecto.UUID.generate()

    assert redirected_to(get(conn, "/admin/events/#{id}/rounds/#{id}/prizegiving")) ==
             "/admin/sign-in"
  end

  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures
  alias GolfScoring.{Competition, Repo, SideCompetitions}
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures

  setup context do
    if context[:board] do
      f = sandbox_fixture!(:both)
      Fixtures.set_round_state!(f.round, :draft)
      %{f: f, conn: authenticate(context.conn, f.admin.email)}
    else
      :ok
    end
  end

  @tag :board
  test "physical result must be finalized and both official tracks must be current", %{
    conn: conn,
    f: f
  } do
    [winner, runner] = [hd(f.entries), hd(f.entries_b)]

    for entry <- [winner, runner] do
      Repo.query!("UPDATE players SET first_name='Alex', surname='Smith' WHERE id=$1", [
        uuid(entry.player_id)
      ])
    end

    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#prizes", "No side challenges")

    view
    |> form("#new-challenge",
      challenge: %{
        type: "closest_to_pin",
        holes: [f.start_hole.id],
        required: true,
        prize: "Weekend drive"
      }
    )
    |> render_submit()

    assert has_element?(view, "#pending-prizes", "Weekend drive")
    click(view, "arm")
    Fixtures.set_round_state!(f.round, :scoring_open)
    render_click(view, "refresh", %{})
    click(view, "open")
    view |> form("form[id^=close-]", %{"complete" => "true"}) |> render_submit()
    closed = ready_round!(f)
    assert {:ok, final} = Competition.finalize_round(closed, actor: f.admin)
    render_click(view, "refresh", %{})
    refute has_element?(view, "#prizes a[href$='/finalization']")
    assert has_element?(view, "#readiness", "on hold")
    before_scores = scores(f)

    for {entry, group} <- [{winner, "1A"}, {runner, "1B"}] do
      assert has_element?(
               view,
               "select[id^=winner-] option[value='#{entry.id}']",
               "Alex Smith (#{group}, #{String.slice(entry.id, -8, 8)})"
             )
    end

    view
    |> form("form[id^=result-]",
      result: %{winner: winner.id, runner: runner.id, distance: "250", notes: "Marker checked"}
    )
    |> render_submit()

    assert has_element?(view, "article", "250 mm")
    view |> form("form[id^=result-]", result: %{distance: "240"}) |> render_submit()
    assert has_element?(view, "article", "240 mm")
    click(view, "verify")
    assert has_element?(view, "article", "Verified result")
    assert has_element?(view, "#pending-prizes", "Weekend drive")
    click(view, "finalize")
    assert has_element?(view, "#readiness", "Ready for prizegiving")
    assert has_element?(view, "article", "Finalized result")

    assert has_element?(
             view,
             "article",
             "Winner · Alex Smith (1A, #{String.slice(winner.id, -8, 8)})"
           )

    assert has_element?(
             view,
             "article",
             "Runner-up · Alex Smith (1B, #{String.slice(runner.id, -8, 8)})"
           )

    assert scores(f) == before_scores
    assert {:ok, _} = Competition.reopen_round(final, "Recheck the card", actor: f.admin)
    assert has_element?(view, "#readiness", "on hold")
    assert has_element?(view, "#prizes a[href$='/finalization']")
  end

  @tag :board
  test "optional cancellation permits prizegiving but cancelled required prizes stay visible", %{
    conn: conn,
    f: f
  } do
    optional = create(f, false, "Optional cup")
    required = create(f, true, "Required cup")
    {:ok, view, _} = live(conn, path(f))

    for c <- [optional, required] do
      view |> element("#board-#{c.id} button[phx-click=cancel]") |> render_click()
      refute has_element?(view, "#board-#{c.id} button")
    end

    assert has_element?(view, "#pending-prizes", "Required cup")
    assert has_element?(view, "#pending-prizes", "cancelled, still required")
    refute has_element?(view, "#pending-prizes", "Optional cup")
  end

  @tag :board
  test "optional unfinished boards do not block an official round", %{conn: conn, f: f} do
    create(f, false, "Optional cup")
    Fixtures.set_round_state!(f.round, :scoring_open)
    closed = ready_round!(f)
    assert {:ok, _} = Competition.finalize_round(closed, actor: f.admin)
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#readiness", "Ready for prizegiving")

    Repo.query!("UPDATE scoring_tracks SET tie_break_policy_identifier='unknown' WHERE id=$1", [
      uuid(f.track.id)
    ])

    render_click(view, "refresh", %{})
    assert has_element?(view, "#readiness", "on hold")
  end

  @tag :board
  test "only an event admin opens play and a changed draft must be checked again", %{
    conn: conn,
    f: f
  } do
    c = create(f, true, "Weekend drive")
    assert {:ok, _} = SideCompetitions.arm_side_competition(f.admin, c)
    Fixtures.set_round_state!(f.round, :scoring_open)
    role!(f, "competition_manager", "active")
    {:ok, view, _} = live(conn, path(f))
    refute has_element?(view, "button[phx-click=open]")
    render_click(view, "open", %{"board_id" => c.id})
    assert has_element?(view, "article", "Armed")
    role!(f, "event_admin", "active")
    assert {:ok, _} = SideCompetitions.open_side_competition(f.admin, c)

    assert {:ok, _} =
             SideCompetitions.close_side_competition(f.admin, c, %{challenge_complete: true})

    assert {:ok, original} =
             SideCompetitions.record_side_competition_result(f.admin, c, %{
               winner_id: hd(f.entries).id
             })

    render_click(view, "refresh", %{})

    {:ok, editor, _} = live(conn, path(f))

    assert {:ok, _} =
             SideCompetitions.correct_side_competition_result(f.admin, c, %{
               winner_id: List.last(f.entries).id,
               expected_updated_at: original.updated_at,
               notes: "Updated board"
             })

    editor |> form("form[id^=result-]", result: %{notes: "From the old form"}) |> render_submit()
    assert has_element?(editor, "#prizes", "The draft changed")
    assert has_element?(editor, "article", "Updated board")
    refute has_element?(editor, "article", "From the old form")

    click(view, "verify")
    assert has_element?(view, "#prizes", "The draft changed")
    assert has_element?(view, "article", "Updated board")
    assert has_element?(view, "article", "Draft result")

    render_click(view, "verify", %{
      "board_id" => c.id,
      "version" => DateTime.to_iso8601(original.updated_at)
    })

    assert has_element?(view, "article", "Draft result")
    role!(f, "event_admin", "revoked")
    click(view, "verify")
    refute has_element?(view, "#prizes")
    assert has_element?(view, "[role=alert]", "unavailable")
  end

  defp create(f, required, prize) do
    {:ok, c} =
      SideCompetitions.create_side_competition(f.admin, f.event.id, f.round.id, %{
        type: :longest_drive,
        round_hole_ids: [f.start_hole.id],
        prizegiving_required: required,
        prize: prize
      })

    c
  end

  defp click(view, event),
    do: view |> element("article button[phx-click=#{event}]") |> render_click()

  defp scores(f),
    do:
      Repo.query!("SELECT * FROM hole_results WHERE round_id=$1 ORDER BY id", [uuid(f.round.id)]).rows

  defp path(f), do: "/admin/events/#{f.event.id}/rounds/#{f.round.id}/prizegiving"
end
