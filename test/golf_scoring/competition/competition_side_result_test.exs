defmodule GolfScoring.Competition.CompetitionSideResultTest do
  use ExUnit.Case, async: false

  import GolfScoringWeb.StandingsFixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Competition
  alias GolfScoring.Competition.CompetitionSideResult
  alias GolfScoring.Repo
  alias GolfScoring.Scoring
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures

  setup context do
    f = if context[:concurrent], do: setup_fixture(:both).fixture, else: sandbox_fixture!(:both)

    [[id]] =
      Repo.query!(
        "SELECT sr.id::text FROM competition_side_results sr JOIN competition_side_memberships m ON m.competition_side_id=sr.competition_side_id WHERE m.round_entry_id=$1",
        [uuid(hd(f.entries).id)]
      ).rows

    %{f: f, result: Repo.get!(CompetitionSideResult, id)}
  end

  test "incomplete scores cannot be marked ready", %{f: f, result: result} do
    assert {:error, :side_not_ready} =
             Competition.mark_side_ready_to_finalize(f.admin, f.event.id, f.round.id, result)

    assert Repo.get!(CompetitionSideResult, result.id).state == :provisional
  end

  test "authorized staff finalize the competitive side only and admins reopen it with a reason",
       %{f: f, result: result} do
    complete_and_certify!(f)
    role!(f, "scoring_support", "active")
    assert {:error, :forbidden} = mark(f, result)
    role!(f, "competition_manager", "active")
    assert {:error, :invalid_transition} = finalize(f, result)
    assert {:ok, %{state: :ready_to_finalize} = ready} = mark(f, result)
    assert {:error, :stale_result} = finalize(f, result)
    assert {:ok, %CompetitionSideResult{state: :finalized} = final} = finalize(f, ready)
    assert {:error, :stale_result} = finalize(f, ready)
    assert {:error, :forbidden} = reopen(f, final)
    role!(f, "event_admin", "active")

    assert {:error, :reason_required} =
             Competition.reopen_side_result(f.admin, f.event.id, f.round.id, final, "  ")

    PaperRecoveryFixtures.set_round_state!(f.round, :finalized)
    assert {:error, :invalid_round} = reopen(f, final)
    PaperRecoveryFixtures.set_round_state!(f.round, :scoring_closed)
    assert {:ok, %{state: :review_required} = reviewed} = reopen(f, final)
    assert {:ok, %{state: :ready_to_finalize}} = mark(f, reviewed)

    assert [
             ["finalize_side_result", nil, %{"standard" => standard, "mystery" => mystery}],
             ["reopen_side_result", "Check returned card", %{}]
           ] =
             Repo.query!(
               """
               SELECT action, reason, changes->'subtotals' FROM audit_events
               WHERE target_type='CompetitionSideResult' AND target_id=$1 AND actor_staff_user_id=$2
                 AND action IN ('finalize_side_result','reopen_side_result') ORDER BY occurred_at
               """,
               [uuid(result.id), uuid(f.admin.id)]
             ).rows

    assert standard > 0 and mystery > standard

    assert [[1]] =
             Repo.query!(
               "SELECT count(*) FROM competition_side_results WHERE competition_side_id=$1",
               [uuid(result.competition_side_id)]
             ).rows
  end

  test "a reopened side requires fresh certification after staff correct a score", %{
    f: f,
    result: result
  } do
    complete_and_certify!(f)
    id = subject(f)
    assert {:ok, ready} = mark(f, result)
    assert {:ok, final} = finalize(f, ready)
    assert {:ok, reviewed} = reopen(f, final)

    assert {:ok, _} =
             Scoring.correct_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: id,
               expected_revision: 1,
               new_gross_strokes: 5,
               reason: "Signed card shows five"
             })

    assert {:error, :side_not_ready} = mark(f, reviewed)

    assert {:ok, _} =
             Scoring.override_hole_verification(f.admin, f.event.id, f.round.id, %{
               hole_result_id: id,
               playing_group_id: f.group.id,
               hole_result_revision: 2,
               reason: "Rechecked signed card"
             })

    assert {:ok, fresh} = mark(f, reviewed)
    assert {:error, :stale_result} = finalize(f, ready)
    assert {:ok, %{state: :finalized}} = finalize(f, fresh)
  end

  test "rejects caller-supplied evidence, other scopes and nested commands", %{
    f: f,
    result: result
  } do
    assert {:error, _} =
             result
             |> Ash.Changeset.for_update(:finalize, %{})
             |> Ash.Changeset.set_context(%{side_transition: make_ref()})
             |> Ash.update(authorize?: false)

    assert {:error, :round_not_found} =
             Competition.finalize_side_result(f.admin, f.event.id, Ecto.UUID.generate(), result)

    assert {:ok, {:error, :outer_transaction_required}} =
             Repo.transaction(fn -> mark(f, result) end)
  end

  test "an open query holds only its own side in review", %{f: f, result: result} do
    complete_and_certify!(f)

    assert {:ok, _} =
             Scoring.query_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: subject(f),
               expected_revision: 1,
               reason: "Check signed card"
             })

    reviewed = Repo.get!(CompetitionSideResult, result.id)
    assert reviewed.state == :review_required
    assert {:error, :side_not_ready} = mark(f, reviewed)

    [[other]] =
      Repo.query!(
        "SELECT competition_side_id::text FROM competition_side_memberships WHERE round_entry_id=$1",
        [uuid(hd(f.entries_b).id)]
      ).rows

    other_result = Repo.get_by!(CompetitionSideResult, competition_side_id: other)
    assert {:ok, %{state: :ready_to_finalize}} = mark(f, other_result)
  end

  test "an unrelated card review still blocks a reviewed side", %{f: f, result: result} do
    complete_and_certify!(f)
    assert {:ok, ready} = mark(f, result)
    assert {:ok, final} = finalize(f, ready)
    assert {:ok, reviewed} = reopen(f, final)

    Repo.query!("UPDATE scorecards SET state='review_required' WHERE round_entry_id=$1", [
      uuid(hd(f.entries).id)
    ])

    assert {:error, :side_not_ready} = mark(f, reviewed)
  end

  test "mark ready completes a resolved review only after the corrected score is certified", %{
    f: f,
    result: result
  } do
    complete_and_certify!(f)
    id = subject(f)

    assert {:ok, %{score_query: query}} =
             Scoring.query_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: id,
               expected_revision: 1,
               reason: "Check card"
             })

    assert {:ok, _} =
             Scoring.resolve_score_query_with_correction(f.admin, f.event.id, f.round.id, %{
               score_query_id: query.id,
               expected_revision: 1,
               new_gross_strokes: 5,
               reason: "Card shows five"
             })

    reviewed = Repo.get!(CompetitionSideResult, result.id)
    assert {:error, :side_not_ready} = mark(f, reviewed)
    card = Repo.get!(Scoring.Scorecard, query.scorecard_id)
    assert card.state == :review_required

    assert {:error, _} =
             card
             |> Ash.Changeset.for_update(:complete_query_review_internal, %{})
             |> Ash.Changeset.set_context(%{side_transition: make_ref()})
             |> Ash.update(authorize?: false)

    assert {:ok, _} =
             Scoring.override_hole_verification(f.admin, f.event.id, f.round.id, %{
               hole_result_id: id,
               playing_group_id: f.group.id,
               hole_result_revision: 2,
               reason: "Verified correction"
             })

    assert {:ok, %{state: :ready_to_finalize}} = mark(f, reviewed)
    assert Repo.reload!(card).state == :complete
  end

  @tag :concurrent
  test "a changed current revision blocks finalization even after readiness", %{
    f: f,
    result: result
  } do
    complete_and_certify!(f)
    assert {:ok, ready} = mark(f, result)
    id = subject(f)

    {:ok, waiting} =
      Repo.transaction(fn ->
        Repo.query!("SELECT id FROM competition_side_results WHERE id=$1 FOR UPDATE", [
          uuid(result.id)
        ])

        {task, backend} = start_command(fn -> finalize(f, ready) end)
        send(task.pid, :go)
        await_result_lock(backend, System.monotonic_time(:millisecond) + 10_000)
        Repo.query!("UPDATE hole_results SET revision=revision+1 WHERE id=$1", [uuid(id)])
        task
      end)

    assert {:error, :side_not_ready} = Task.await(waiting, 15_000)
    assert Repo.get!(CompetitionSideResult, ready.id).state == :ready_to_finalize
  end

  @tag :concurrent
  test "concurrent finalize, reopen and correction cannot apply stale commands", %{
    f: f,
    result: result
  } do
    complete_and_certify!(f)
    assert {:ok, ready} = mark(f, result)
    id = subject(f)

    [finalized, correction, reopened] =
      race([
        fn -> finalize(f, ready) end,
        fn ->
          Scoring.correct_hole_result(f.admin, f.event.id, f.round.id, %{
            hole_result_id: id,
            expected_revision: 1,
            new_gross_strokes: 5,
            reason: "Card mismatch"
          })
        end,
        fn -> reopen(f, ready) end
      ])

    assert {:ok, %{state: :finalized}} = finalized
    assert {:error, :unsupported_side_result_state} = correction
    assert reopened in [{:error, :invalid_transition}, {:error, :stale_result}]
    assert Repo.get!(CompetitionSideResult, ready.id).state == :finalized

    assert [[1, 4]] =
             Repo.query!("SELECT revision,gross_strokes FROM hole_results WHERE id=$1", [uuid(id)]).rows
  end

  defp await_result_lock(pid, deadline) do
    [[waiting]] =
      Repo.query!(
        """
        SELECT pg_backend_pid() = ANY(pg_blocking_pids($1)) AND
          (SELECT count(DISTINCT relation) FROM pg_locks
           WHERE pid=$1 AND granted AND mode='RowShareLock'
             AND relation IN ('rounds'::regclass,'competition_sides'::regclass,'competition_side_results'::regclass)) = 3
        """,
        [pid]
      ).rows

    unless waiting do
      assert System.monotonic_time(:millisecond) < deadline,
             "finalizer did not lock round and side before result"

      Process.sleep(10)
      await_result_lock(pid, deadline)
    end
  end

  defp race(commands) do
    {tasks, pids} = commands |> Enum.map(&start_command/1) |> Enum.unzip()
    assert length(Enum.uniq(pids)) == length(tasks)
    Enum.each(tasks, &send(&1.pid, :go))
    Enum.map(tasks, &Task.await(&1, 15_000))
  end

  defp start_command(command) do
    parent = self()

    task =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
          send(parent, {:connected, pid})

          receive do
            :go -> command.()
          after
            10_000 -> raise "start timeout"
          end
        end)
      end)

    assert_receive {:connected, pid}, 10_000
    {task, pid}
  end

  defp subject(f) do
    [[id]] =
      Repo.query!(
        "SELECT h.id::text FROM hole_results h JOIN scorecards c ON c.id=h.scorecard_id WHERE c.round_entry_id=$1 AND h.round_hole_id=$2",
        [uuid(hd(f.entries).id), uuid(f.start_hole.id)]
      ).rows

    id
  end

  defp mark(f, result),
    do: Competition.mark_side_ready_to_finalize(f.admin, f.event.id, f.round.id, result)

  defp finalize(f, result),
    do: Competition.finalize_side_result(f.admin, f.event.id, f.round.id, result)

  defp reopen(f, result),
    do:
      Competition.reopen_side_result(
        f.admin,
        f.event.id,
        f.round.id,
        result,
        "Check returned card"
      )
end
