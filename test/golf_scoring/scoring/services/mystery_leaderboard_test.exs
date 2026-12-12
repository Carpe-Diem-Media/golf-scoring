defmodule GolfScoring.Scoring.Services.MysteryLeaderboardTest do
  use ExUnit.Case, async: true

  alias GolfScoring.Competition.{MysteryHoleRule, MysteryReveal, ScoringTrack}
  alias GolfScoring.Scoring.Services.Leaderboard

  @mapping Map.new(1..18, &{to_string(&1), &1})
  @track %ScoringTrack{
    id: "track",
    round_id: "round",
    track_type: :mystery,
    configuration_state: :locked,
    aggregation_policy_identifier: "mystery_v1",
    tie_break_policy_identifier: "mystery_holes_then_countback_v1"
  }
  @rule %MysteryHoleRule{
    id: "rule",
    scoring_track_id: "track",
    round_id: "round",
    round_hole_id: "1",
    rule: :both
  }
  @reveal %MysteryReveal{id: "reveal", mystery_hole_rule_id: "rule"}

  test "a hidden hole is omitted even for a complete side" do
    assert {:ok, %{pending_message: "Mystery result pending…", rows: [row]}} =
             Leaderboard.project_mystery(@track, [side("a", [2, 3])], @mapping, [@rule], [])

    assert %{subtotal: 17, holes_completed: 17, position: 1} = row
  end

  test "only matching global reveals activate a rule, independently per hole" do
    second = %{@rule | id: "second", round_hole_id: "18", rule: :worst}
    sides = [side("a", [2, 3], [4, 1])]

    assert {:ok, %{pending_message: "Mystery result pending…", rows: [partial]}} =
             Leaderboard.project_mystery(@track, sides, @mapping, [@rule, second], [@reveal])

    assert %{subtotal: 21, holes_completed: 17} = partial

    assert {:ok, %{pending_message: nil, rows: [complete]}} =
             Leaderboard.project_mystery(@track, sides, @mapping, [@rule, second], [
               @reveal,
               %MysteryReveal{id: "r2", mystery_hole_rule_id: "second"}
             ])

    assert %{subtotal: 22, holes_completed: 18} = complete
  end

  test "Mystery subtotal precedes back nine, and a correction reranks the sides" do
    a = side("a", [1, 1], [4, 1])
    b = side("b", [3, 1], [2, 1])

    assert {:ok, %{rows: [first, second]}} =
             Leaderboard.project_mystery(@track, [a, b], @mapping, [@rule], [@reveal])

    assert %{side_id: "b", position: 1, subtotal: 22} = first
    assert %{side_id: "a", position: 2, subtotal: 22} = second

    corrected = side("a", [3, 1], [4, 1])

    assert {:ok, %{rows: [%{side_id: "a", subtotal: 24, position: 1}, _]}} =
             Leaderboard.project_mystery(@track, [b, corrected], @mapping, [@rule], [@reveal])
  end

  test "V1 solo normalization applies only to known results" do
    for {rule, expected} <- [best: 3, worst: 2, both: 5] do
      assert {:ok, %{rows: [row]}} =
               Leaderboard.project_mystery(
                 @track,
                 [side("solo", [3], [1])],
                 @mapping,
                 [%{@rule | rule: rule}],
                 [@reveal]
               )

      assert row.subtotal == 17 + expected
    end

    pair = side("a", [3, 1])

    missing =
      update_in(pair.holes, fn [first | rest] ->
        [one, two] = first.members

        [
          %{
            first
            | members: [
                one,
                %{two | status: :pending, points: nil, revision: nil, hole_result_id: nil}
              ]
          }
          | rest
        ]
      end)

    assert {:ok, %{rows: [%{subtotal: 17, holes_completed: 17}]}} =
             Leaderboard.project_mystery(@track, [missing], @mapping, [@rule], [@reveal])
  end

  test "a solo withdrawal before the last hole stays unranked across reveal" do
    solo = side("withdrawn", [1], [1])
    final = List.last(solo.holes)
    [member] = final.members

    excluded = %{
      member
      | withdrawal_applicability: :not_applicable,
        ruling_id: "withdrawal",
        status: :excluded,
        points: nil,
        hole_result_id: nil,
        revision: nil
    }

    withdrawn = %{
      solo
      | side_result: %{state: :review_required},
        holes: List.replace_at(solo.holes, -1, %{final | members: [excluded]})
    }

    rule = %{@rule | round_hole_id: "18"}

    for reveals <- [[], [@reveal]] do
      assert {:ok, %{rows: [row]}} =
               Leaderboard.project_mystery(@track, [withdrawn], @mapping, [rule], reveals)

      assert %{position: nil, subtotal: 17, holes_completed: 17, display_status: :under_review} =
               row
    end
  end

  test "rejects missing, duplicate or foreign rules and unlocked tracks" do
    for rules <- [
          [],
          [@rule, @rule],
          [%{@rule | scoring_track_id: "other"}],
          [%{@rule | round_id: "other"}]
        ] do
      assert {:error, :inconsistent_evidence} =
               Leaderboard.project_mystery(@track, [], @mapping, rules, [])
    end

    assert {:error, :inconsistent_evidence} =
             Leaderboard.project_mystery(
               %{@track | configuration_state: :draft},
               [],
               @mapping,
               [@rule],
               []
             )
  end

  defp side(id, first, last \\ [1, 1]) do
    holes =
      for n <- 1..18 do
        values = Map.get(%{1 => first, 18 => last}, n, List.duplicate(1, length(first)))

        members =
          for {p, i} <- Enum.with_index(values) do
            %{
              round_entry_id: "#{id}-#{i}",
              round_hole_id: to_string(n),
              play_index: n - 1,
              hole_result_id: "#{id}-#{i}-#{n}",
              revision: 1,
              points: p,
              status: :recorded,
              withdrawal_applicability: :applicable,
              ruling_id: nil,
              unresolved_reason: nil
            }
          end

        %{round_hole_id: to_string(n), play_index: n - 1, members: members}
      end

    %{side_id: id, side_result: %{state: :provisional}, holes: holes}
  end
end
