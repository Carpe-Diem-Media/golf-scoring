defmodule GolfScoring.Security.MysterySecrecyTest do
  use ExUnit.Case, async: false
  import GolfScoringWeb.StandingsFixtures
  alias GolfScoring.Scoring

  test "a committed reveal changes only its own hole in the serialized standings" do
    %{fixture: f} = setup_fixture(:two_rules)
    round_id = f.round.id
    Phoenix.PubSub.subscribe(GolfScoring.PubSub, "round:#{round_id}")

    initial = snapshot(f, 0)
    submit_group(f, f.group, f.entries, 0)
    assert snapshot(f, 0) == initial
    refute_received {:mystery_reveal_changed, _}

    submit_group(f, f.group_b, f.entries_b, 0)
    assert_received {:mystery_reveal_changed, first}
    assert first == %{round_id: round_id}
    partial = snapshot(f, 1)

    submit_group(f, f.group, f.entries, 1)
    assert snapshot(f, 1) == partial
    refute_received {:mystery_reveal_changed, _}

    submit_group(f, f.group_b, f.entries_b, 1)
    assert_received {:mystery_reveal_changed, second}
    assert second == %{round_id: round_id}
    snapshot(f, 2)
  end

  defp submit_group(f, group, entries, index) do
    hole = Enum.at(f.route, index)
    {:ok, receipt} = submit(f, group, entries, hole, index)
    assert_received {:group_hole_submitted, payload}

    assert payload == %{
             round_id: f.round.id,
             playing_group_id: group.id,
             round_hole_id: hole.id,
             hole_submission_id: receipt.id,
             scoring_revision: index + 1
           }
  end

  defp snapshot(f, completed) do
    {:ok, board} = Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)
    assert board.pending_message == if(completed < 2, do: "Mystery result pending…")
    assert length(board.mystery) == 2

    for row <- board.mystery do
      assert row.holes_completed == completed

      assert Enum.sort(Map.keys(row)) == [
               :display_status,
               :holes_completed,
               :position,
               :side_id,
               :subtotal
             ]
    end

    Jason.encode!(board.mystery)
  end
end
