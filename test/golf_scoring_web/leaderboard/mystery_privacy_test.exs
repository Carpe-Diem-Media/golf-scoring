defmodule GolfScoringWeb.Leaderboard.MysteryPrivacyTest do
  use GolfScoring.DataCase, async: false

  alias GolfScoring.Competition.{MysteryReveal, ScoringTrack}
  alias GolfScoring.Scoring
  alias GolfScoring.Scoring.Services.{Leaderboard, PaperRecoveryFixtures}

  test "the serialized projection is invariant until the last group submits" do
    f = PaperRecoveryFixtures.setup_two_group_mystery_fixture!()
    %{track: track, rule: rule} = f.mystery

    Repo.query!(
      "UPDATE scoring_tracks SET configuration_state = 'locked' WHERE id = $1::uuid",
      [Ecto.UUID.dump!(track.id)]
    )

    locked = Repo.get!(ScoringTrack, track.id)
    submit!(f, f.group, f.entries)
    assert [] == Repo.all(from r in MysteryReveal, where: r.mystery_hole_rule_id == ^rule.id)

    mapping =
      Map.new(1..18, fn n -> {if(n == 1, do: rule.round_hole_id, else: to_string(n)), n} end)

    foreign = %MysteryReveal{id: "other", mystery_hole_rule_id: "unrelated"}

    outputs =
      for type <- [:best, :worst, :both], hidden <- [0, 5] do
        sides = [side("a", mapping, hidden), side("b", mapping, 2)]

        assert {:ok, result} =
                 Leaderboard.project_mystery(locked, sides, mapping, [%{rule | rule: type}], [
                   foreign
                 ])

        Jason.encode!(result)
      end

    assert [json] = Enum.uniq(outputs)

    assert Jason.decode!(json) == %{
             "pending_message" => "Mystery result pending…",
             "rows" =>
               for(
                 id <- ["a", "b"],
                 do: %{
                   "side_id" => id,
                   "position" => 1,
                   "subtotal" => 17,
                   "holes_completed" => 17,
                   "display_status" => "provisional"
                 }
               )
           }

    submit!(f, f.group_b, f.entries_b)
    assert [reveal] = Repo.all(from r in MysteryReveal, where: r.mystery_hole_rule_id == ^rule.id)

    assert {:ok,
            %{
              pending_message: nil,
              rows: [%{side_id: "b", subtotal: 19}, %{side_id: "a", subtotal: 17}]
            }} =
             Leaderboard.project_mystery(
               locked,
               [side("a", mapping, 0), side("b", mapping, 2)],
               mapping,
               [rule],
               [reveal]
             )
  end

  defp submit!(f, group, entries) do
    command = %{
      client_submission_id: Ecto.UUID.generate(),
      playing_group_id: group.id,
      round_hole_id: f.start_hole.id,
      expected_group_score_revision: 0,
      captured_at: DateTime.utc_now(),
      results: Enum.map(entries, &%{round_entry_id: &1.id, outcome: :holed_out, gross_strokes: 4})
    }

    assert {:ok, _} = Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, command)
  end

  defp side(id, mapping, hidden) do
    holes =
      for {hole, n} <- Enum.sort_by(mapping, &elem(&1, 1)) do
        member = %{
          round_entry_id: "private-#{id}",
          round_hole_id: hole,
          play_index: n - 1,
          hole_result_id: "private-result-#{n}",
          revision: 1,
          points: if(n == 1, do: hidden, else: 1),
          status: :recorded,
          withdrawal_applicability: :applicable,
          ruling_id: nil,
          unresolved_reason: nil
        }

        %{round_hole_id: hole, play_index: n - 1, members: [member]}
      end

    %{side_id: id, side_result: %{state: :provisional}, holes: holes}
  end
end
