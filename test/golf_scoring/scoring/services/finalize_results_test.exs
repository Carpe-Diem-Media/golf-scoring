defmodule GolfScoring.Scoring.Services.FinalizeResultsTest do
  use ExUnit.Case, async: false
  import GolfScoringWeb.StandingsFixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Competition
  alias GolfScoring.Repo
  alias GolfScoring.Scoring
  alias GolfScoring.Scoring.Services.{FinalizationReadiness, FinalizeResults}

  setup do
    setup_fixture(:both)
  end

  test "publishes both tied tracks only after the round closes and withdraws them on reopen", %{
    fixture: f
  } do
    closed = ready_round!(f)

    assert {:ok, %{state: :finalized} = final} =
             Competition.finalize_round(closed, actor: f.admin)

    assert {:ok, %{official?: true} = board} =
             Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)

    for rows <- [board.standard, board.mystery] do
      assert [
               %{position: 1, display_status: :official},
               %{position: 1, display_status: :official}
             ] = rows
    end

    assert {:error, _} = Competition.reopen_round(final, " ", actor: f.admin)
    assert {:ok, current} = Competition.reopen_round(final, "Check signed card", actor: f.admin)
    assert {:error, _} = FinalizeResults.run(f.admin, closed)

    assert [["round_finalized", nil], ["round_reopened", "Check signed card"]] =
             Repo.query!(
               "SELECT action, context->>'reason' FROM audit_events WHERE target_id=$1 AND action IN ('round_finalized','round_reopened') ORDER BY occurred_at",
               [uuid(closed.id)]
             ).rows

    assert {:ok, %{official?: false} = reopened} =
             Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)

    for track <- [:standard, :mystery] do
      assert Enum.map(board[track], &%{&1 | display_status: :provisional}) == reopened[track]
    end

    assert {:ok, _} = FinalizeResults.run(f.admin, current)
    assert {:ok, ^board} = Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)
  end

  test "checks current side, query, reveal and score evidence inside the action", %{fixture: f} do
    submit(f, f.group, f.entries, f.start_hole, 0)

    [[id] | _] =
      Repo.query!("SELECT id::text FROM hole_results WHERE round_id=$1", [uuid(f.round.id)]).rows

    assert {:ok, _} =
             Scoring.query_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: id,
               expected_revision: 1,
               reason: "Check signed card"
             })

    closed = Competition.close_scoring!(f.round, actor: f.admin)
    assert {:error, {:blocked, blockers}} = FinalizeResults.run(f.admin, closed)
    assert :mystery_reveal_pending in blockers
    assert Enum.any?(blockers, &match?({:side_not_terminal, _}, &1))
    assert Enum.any?(blockers, &match?({:open_score_query, _}, &1))
    assert Enum.any?(blockers, &match?({:missing_hole_result, _, _}, &1))
    assert {:verification_required, id, 1} in blockers
  end

  test "requires active admin authority and reproducible track policies", %{fixture: f} do
    closed = ready_round!(f)
    role!(f, "competition_manager", "active")
    assert {:error, _} = FinalizeResults.run(f.admin, closed)
    role!(f, "event_admin", "active")
    assert {:ok, {:error, _}} = Repo.transaction(fn -> FinalizeResults.run(f.admin, closed) end)

    for track <- [f.track, f.mystery] do
      Repo.query!("UPDATE scoring_tracks SET tie_break_policy_identifier='unknown' WHERE id=$1", [
        uuid(track.id)
      ])

      assert {:error, {:blocked, [:standings_not_reproducible]}} =
               FinalizeResults.run(f.admin, closed)

      Repo.query!("UPDATE scoring_tracks SET tie_break_policy_identifier=$2 WHERE id=$1", [
        uuid(track.id),
        track.tie_break_policy_identifier
      ])
    end

    Repo.query!("UPDATE round_entries SET participation_status='disqualified' WHERE id=$1", [
      uuid(hd(f.entries).id)
    ])

    assert {:error, {:blocked, blockers}} = FinalizeResults.run(f.admin, closed)
    assert Enum.any?(blockers, &match?({:eligibility_unresolved, _}, &1))
  end

  test "a revision committed while waiting for the last lock invalidates a clear report", %{
    fixture: f
  } do
    closed = ready_round!(f)
    assert {:ok, %{ready?: true}} = FinalizationReadiness.run(f.admin, f.event.id, f.round.id)
    parent = self()
    Phoenix.PubSub.subscribe(GolfScoring.PubSub, "round:#{closed.id}")

    {:ok, {waiting, id}} =
      Repo.transaction(fn ->
        Repo.query!("SELECT id FROM mystery_hole_rules WHERE id=$1 FOR UPDATE", [uuid(f.rule.id)])

        task =
          Task.async(fn ->
            Sandbox.unboxed_run(Repo, fn ->
              [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
              send(parent, {:connected, pid})
              FinalizeResults.run(f.admin, closed)
            end)
          end)

        assert_receive {:connected, pid}, 10_000
        await_lock(pid, System.monotonic_time(:millisecond) + 10_000)

        [[id]] =
          Repo.query!(
            "UPDATE hole_results SET revision=2 WHERE id=(SELECT id FROM hole_results WHERE round_id=$1 LIMIT 1) RETURNING id::text",
            [uuid(closed.id)]
          ).rows

        {task, id}
      end)

    assert {:error, {:blocked, [{:verification_required, ^id, 2}]}} = Task.await(waiting, 15_000)
    assert Repo.get!(Competition.Round, closed.id).state == :scoring_closed
    refute_received {:round_standings_changed, _}

    assert [] ==
             Repo.query!(
               "SELECT 1 FROM audit_events WHERE target_id=$1 AND action='round_finalized'",
               [uuid(closed.id)]
             ).rows
  end

  defp await_lock(pid, deadline) do
    [[waiting]] =
      Repo.query!(
        """
        SELECT pg_backend_pid() = ANY(pg_blocking_pids($1)) AND
          (SELECT count(DISTINCT relation) FROM pg_locks
           WHERE pid=$1 AND granted AND mode='RowShareLock'
           AND relation IN ('rounds'::regclass, 'competition_sides'::regclass,
             'competition_side_results'::regclass,'scorecards'::regclass,'mystery_hole_rules'::regclass)) = 5
        """,
        [pid]
      ).rows

    unless waiting do
      assert System.monotonic_time(:millisecond) < deadline,
             "finalizer did not reach the Mystery rule under GLS-30 locks"

      Process.sleep(10)
      await_lock(pid, deadline)
    end
  end
end
