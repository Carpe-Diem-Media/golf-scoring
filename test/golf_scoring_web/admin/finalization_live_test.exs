defmodule GolfScoringWeb.Admin.FinalizationLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures

  test "round finalization requires a staff session", %{conn: conn} do
    id = Ecto.UUID.generate()

    assert redirected_to(get(conn, "/admin/events/#{id}/rounds/#{id}/finalization")) ==
             "/admin/sign-in"
  end

  alias GolfScoring.{Competition, Repo, Scoring}
  alias GolfScoring.Scoring.Services.LoadStandardStandings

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

  # Keep immutable score revisions inside the sandbox. The staff LiveView above
  # uses a separate read-only snapshot, which requires its own connection.
  test "republishing after a corrected Mystery hole recalculates both official tracks" do
    f = sandbox_fixture!(:both)
    closed = ready_round!(f)
    assert {:ok, final} = Competition.finalize_round(closed, actor: f.admin)
    board = published_tracks(final)
    assert {:ok, reopened} = Competition.reopen_round(final, "Check signed card", actor: f.admin)
    side = correct_revealed_hole!(f)
    side_id = side.competition_side_id

    assert {:ok, ready} =
             Competition.mark_side_ready_to_finalize(f.admin, f.event.id, f.round.id, side)

    assert {:ok, _} = Competition.finalize_side_result(f.admin, f.event.id, f.round.id, ready)
    assert {:ok, republished} = Competition.finalize_round(reopened, actor: f.admin)
    updated = published_tracks(republished)

    for track <- [:standard, :mystery] do
      old = Enum.find(board[track], &(&1.side_id == side_id))

      assert [
               %{side_id: ^side_id, position: 1, subtotal: total},
               %{position: 2}
             ] = updated[track]

      assert total > old.subtotal
    end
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

  defp published_tracks(%{state: :finalized} = round) do
    {:ok, {:ok, board, _}} =
      Repo.transaction(fn ->
        LoadStandardStandings.locked_round(round)
      end)

    board
  end

  defp correct_revealed_hole!(f) do
    [[side_id, hole_result_id]] =
      Repo.query!(
        """
        SELECT m.competition_side_id::text, h.id::text
        FROM competition_side_memberships m
        JOIN scorecards s ON s.round_entry_id=m.round_entry_id
        JOIN hole_results h ON h.scorecard_id=s.id
        WHERE m.round_entry_id=$1 AND h.round_hole_id=$2
        """,
        [uuid(hd(f.entries).id), uuid(f.start_hole.id)]
      ).rows

    result = Repo.get_by!(Competition.CompetitionSideResult, competition_side_id: side_id)

    assert {:ok, reviewed} =
             Competition.reopen_side_result(
               f.admin,
               f.event.id,
               f.round.id,
               result,
               "Check signed card"
             )

    assert {:ok, _} =
             Scoring.correct_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: hole_result_id,
               expected_revision: 1,
               new_gross_strokes: 2,
               reason: "Signed card shows two"
             })

    assert {:ok, _} =
             Scoring.override_hole_verification(f.admin, f.event.id, f.round.id, %{
               hole_result_id: hole_result_id,
               playing_group_id: f.group.id,
               hole_result_revision: 2,
               reason: "Rechecked signed card"
             })

    reviewed
  end

  defp path(f), do: "/admin/events/#{f.event.id}/rounds/#{f.round.id}/finalization"
end
