defmodule GolfScoringWeb.Admin.FinalizationLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures

  test "round finalization requires a staff session", %{conn: conn} do
    id = Ecto.UUID.generate()

    assert redirected_to(get(conn, "/admin/events/#{id}/rounds/#{id}/finalization")) ==
             "/admin/sign-in"
  end

  alias GolfScoring.{Repo, Scoring}

  setup context do
    if context[:fixture], do: setup_fixture(:both), else: :ok
  end

  @tag :fixture
  test "shows missing scores and side blockers only to authorized event staff", %{
    fixture: f,
    conn: conn
  } do
    conn = authenticate(conn, f.admin.email)
    {:ok, other, _} = live(conn, String.replace(path(f), f.event.id, Ecto.UUID.generate()))
    assert has_element?(other, "[role=alert]", "unavailable")
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#blocker-missing_hole_result summary", "Details (72)")
    assert has_element?(view, "#blocker-missing_hole_result li", "hole 1")
    assert has_element?(view, "#blocker-side_not_terminal summary", "Details (2)")
    refute has_element?(view, "#finalize-round")
    render_click(view, "finalize", %{})
    assert has_element?(view, "#finalization", "No change")
    role!(f, "event_admin", "revoked")
    view |> element("#refresh-finalization") |> render_click()
    refute has_element?(view, "#finalization")
  end

  @tag :fixture
  test "identifies disputed scores and directs staff to the query list", %{fixture: f, conn: conn} do
    submit(f, f.group, f.entries, f.start_hole, 0)

    [[id] | _] =
      Repo.query!("SELECT id::text FROM hole_results WHERE round_id=$1", [uuid(f.round.id)]).rows

    assert {:ok, _} =
             Scoring.query_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: id,
               expected_revision: 1,
               reason: "Check signed card"
             })

    {:ok, view, _} = live(authenticate(conn, f.admin.email), path(f))
    assert has_element?(view, "#blocker-open_score_query li", "hole")
    assert has_element?(view, "#blocker-open_score_query a[href$='/score-queries']")
    assert has_element?(view, "#blocker-verification_required li", "hole")
  end

  @tag :fixture
  test "checks both sides, closes scoring and republishes both tracks after a reasoned reopen", %{
    fixture: f,
    conn: conn
  } do
    complete_and_certify!(f)
    {:ok, view, _} = live(authenticate(conn, f.admin.email), path(f))

    for _ <- 1..2, step <- ["Mark ready", "Finalize side"] do
      view |> element("#blocker-side_not_terminal li:first-child button", step) |> render_click()
    end

    view |> element("#close-scoring") |> render_click()
    view |> element("#finalize-round") |> render_click()
    assert has_element?(view, "#publication", "Official standings")

    assert {:ok, %{official?: true} = board} =
             Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)

    view |> form("#reopen-round", round: %{reason: " "}) |> render_submit()
    assert has_element?(view, "#reopen-round")
    view |> form("#reopen-round", round: %{reason: "Check signed card"}) |> render_submit()

    assert [["Check signed card"]] =
             Repo.query!(
               "SELECT context->>'reason' FROM audit_events WHERE target_id=$1 AND action='round_reopened'",
               [uuid(f.round.id)]
             ).rows

    assert {:ok, %{official?: false}} =
             Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)

    view |> element("#finalize-round") |> render_click()
    assert {:ok, ^board} = Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)
  end

  @tag :fixture
  test "rechecks stale readiness and rejects forged manager publication", %{
    fixture: f,
    conn: conn
  } do
    ready_round!(f)
    {:ok, view, _} = live(authenticate(conn, f.admin.email), path(f))
    assert has_element?(view, "#finalize-round")

    Repo.query!("UPDATE scoring_tracks SET tie_break_policy_identifier='unknown' WHERE id=$1", [
      uuid(f.track.id)
    ])

    view |> element("#finalize-round") |> render_click()
    assert has_element?(view, "#blocker-standings_not_reproducible")

    Repo.query!("UPDATE scoring_tracks SET tie_break_policy_identifier=$2 WHERE id=$1", [
      uuid(f.track.id),
      f.track.tie_break_policy_identifier
    ])

    role!(f, "competition_manager", "active")
    view |> element("#refresh-finalization") |> render_click()
    assert has_element?(view, "#publication", "Ready to finalize")
    refute has_element?(view, "#finalize-round")
    render_click(view, "finalize", %{})

    assert {:ok, %{official?: false}} =
             Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)
  end

  defp path(f), do: "/admin/events/#{f.event.id}/rounds/#{f.round.id}/finalization"
end
