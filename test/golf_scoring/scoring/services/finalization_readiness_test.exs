defmodule GolfScoring.Scoring.Services.FinalizationReadinessTest do
  use ExUnit.Case, async: false

  import GolfScoringWeb.StandingsFixtures
  alias GolfScoring.Competition.Services.ExcludeCompetitionSideBeforeHole
  alias GolfScoring.Repo
  alias GolfScoring.Scoring
  alias GolfScoring.Scoring.Services.{FinalizationReadiness, PaperRecoveryFixtures}

  setup context do
    setup_fixture(Map.get(context, :tracks, :both))
  end

  test "reports incomplete scoring, outstanding sides and pending reveal", %{fixture: f} do
    assert {:ok, %{ready?: false, blockers: blockers}} =
             FinalizationReadiness.run(f.admin, f.event.id, f.round.id)

    assert :scoring_not_closed in blockers
    assert :mystery_reveal_pending in blockers
    assert Enum.count(blockers, &match?({:missing_hole_result, _, _}, &1)) == 72
    assert Enum.count(blockers, &match?({:side_not_terminal, _}, &1)) == 2
  end

  @tag tracks: :two_rules
  test "every configured Mystery hole requires a committed reveal", %{fixture: f} do
    for {hole, index} <- Enum.with_index(Enum.take(f.route, 2)) do
      submit(f, f.group, f.entries, hole, index)
      submit(f, f.group_b, f.entries_b, hole, index)
      assert {:ok, %{blockers: blockers}} = assess(f)
      assert :mystery_reveal_pending in blockers == (index == 0)
    end
  end

  test "explicit pre-play exclusion removes only that side's scoring obligations", %{fixture: f} do
    [[side]] =
      Repo.query!(
        "SELECT competition_side_id::text FROM competition_side_memberships WHERE round_entry_id=$1",
        [uuid(hd(f.entries).id)]
      ).rows

    assert {:ok, _} =
             ExcludeCompetitionSideBeforeHole.run(
               f.admin,
               f.event.id,
               f.round.id,
               f.competition.id,
               side,
               f.group.id,
               f.start_hole.id,
               %{reason: "Side excluded before play", confirm_hole_unplayed?: true}
             )

    assert {:ok, %{blockers: blockers}} = assess(f)
    refute {:side_not_terminal, side} in blockers
    assert Enum.count(blockers, &match?({:missing_hole_result, _, _}, &1)) == 36
    assert :mystery_reveal_pending in blockers
    submit(f, f.group_b, f.entries_b, f.start_hole, 0)
    assert {:ok, %{blockers: after_reveal}} = assess(f)
    refute :mystery_reveal_pending in after_reveal
  end

  test "rejects an unrelated round, unauthorized staff and ambient transactions", %{fixture: f} do
    assert {:error, :not_found_or_forbidden} =
             FinalizationReadiness.run(f.admin, f.event.id, Ecto.UUID.generate())

    assert {:ok, {:error, :outer_transaction_required}} = Repo.transaction(fn -> assess(f) end)
    role!(f, "event_admin", "revoked")
    assert {:error, :not_found_or_forbidden} = assess(f)
  end

  test "a current dispute and lack of independent certification block the round", %{fixture: f} do
    submit(f, f.group, f.entries, f.start_hole, 0)

    [[result] | _] =
      Repo.query!("SELECT id::text FROM hole_results WHERE round_id=$1", [uuid(f.round.id)]).rows

    assert {:ok, _} =
             Scoring.query_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: result,
               expected_revision: 1,
               reason: "Check score"
             })

    assert {:ok, %{blockers: blockers}} = assess(f)
    assert {:verification_required, result, 1} in blockers
    assert Enum.any?(blockers, &match?({:open_score_query, _}, &1))
    assert Enum.any?(blockers, &match?({:scorecard_under_review, _}, &1))
    assert :mystery_reveal_pending in blockers
    refute inspect(blockers) =~ f.rule.id
  end

  test "recomputes tied tracks, certification, eligibility and policies after a clear report", %{
    fixture: f
  } do
    for {group, entries} <- [{f.group, f.entries}, {f.group_b, f.entries_b}],
        {hole, index} <- Enum.with_index(f.route) do
      submit(f, group, entries, hole, index)
    end

    round = uuid(f.round.id)

    results =
      Repo.query!(
        """
        SELECT h.id::text, e.playing_group_id::text FROM hole_results h
        JOIN scorecards c ON c.id=h.scorecard_id JOIN round_entries e ON e.id=c.round_entry_id
        WHERE h.round_id=$1
        """,
        [round]
      ).rows

    assert length(results) == 72

    for [id, group] <- results do
      assert {:ok, _} =
               Scoring.override_hole_verification(f.admin, f.event.id, f.round.id, %{
                 hole_result_id: id,
                 playing_group_id: group,
                 hole_result_revision: 1,
                 reason: "Checked signed card"
               })
    end

    PaperRecoveryFixtures.set_round_state!(f.round, :scoring_closed)

    Repo.query!(
      "UPDATE competition_side_results SET state='finalized' WHERE competition_side_id IN (SELECT id FROM competition_sides WHERE round_id=$1)",
      [round]
    )

    assert {:ok, %{ready?: true, blockers: []}} = assess(f)
    [[result, _] | _] = results
    Repo.query!("UPDATE hole_results SET revision=2 WHERE id=$1", [uuid(result)])
    assert {:ok, %{ready?: false, blockers: [{:verification_required, ^result, 2}]}} = assess(f)

    Repo.query!("UPDATE round_entries SET participation_status='disqualified' WHERE id=$1", [
      uuid(hd(f.entries).id)
    ])

    assert {:ok, %{blockers: blockers}} = assess(f)
    assert Enum.any?(blockers, &match?({:eligibility_unresolved, _}, &1))

    for track <- [f.track, f.mystery] do
      Repo.query!("UPDATE scoring_tracks SET tie_break_policy_identifier='unknown' WHERE id=$1", [
        uuid(track.id)
      ])

      assert {:ok, %{ready?: false, blockers: blocked}} = assess(f)
      assert :standings_not_reproducible in blocked

      Repo.query!("UPDATE scoring_tracks SET tie_break_policy_identifier=$2 WHERE id=$1", [
        uuid(track.id),
        track.tie_break_policy_identifier
      ])
    end
  end

  defp assess(f), do: FinalizationReadiness.run(f.admin, f.event.id, f.round.id)

  defp submit(f, group, entries, hole, index) do
    assert {:ok, _} =
             Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, %{
               client_submission_id: Ecto.UUID.generate(),
               playing_group_id: group.id,
               round_hole_id: hole.id,
               expected_group_score_revision: index,
               captured_at: DateTime.utc_now(),
               results:
                 Enum.map(
                   entries,
                   &%{round_entry_id: &1.id, outcome: :holed_out, gross_strokes: 4}
                 )
             })
  end
end
