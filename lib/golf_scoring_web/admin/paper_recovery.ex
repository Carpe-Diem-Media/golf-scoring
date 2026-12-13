defmodule GolfScoringWeb.Admin.PaperRecovery do
  @moduledoc "Builds a staff paper card for the group's next unsubmitted hole."
  alias GolfScoring.Scoring.Services.SubmitGroupHole
  @max_bigint 9_223_372_036_854_775_807

  def card(
        %{event_state: :live, round_state: :scoring_open, state: state, revision: revision} =
          group
      )
      when state in [:not_started, :playing] and revision in 0..17 do
    players =
      for m <- group.members,
          m.registration_status in [:expected, :checked_in],
          m.participation_status in [:not_started, :active],
          do: m

    with {id, number} when not is_nil(id) <- next_hole(group),
         [_ | _] <- players do
      %{id: Ecto.UUID.generate(), hole: id, number: number, players: players}
    else
      _ -> nil
    end
  end

  def card(_), do: nil

  defp next_hole(%{revision: 0, receipt: nil} = group), do: {group.start_id, group.number}

  defp next_hole(%{revision: n, receipt: %{revision: n} = receipt}),
    do: {receipt.next_id, receipt.next_number}

  defp next_hole(_), do: nil

  def submit(%{paper: card} = assigns, %{"scores" => scores, "reason" => reason})
      when is_map(scores) do
    command = %{
      client_submission_id: card.id,
      playing_group_id: assigns.group,
      round_hole_id: card.hole,
      expected_group_score_revision: assigns.data.revision,
      captured_at: DateTime.utc_now(),
      results: Enum.map(card.players, &result(&1.id, scores[&1.id]))
    }

    SubmitGroupHole.run_paper_recovery(
      assigns.staff,
      assigns.event,
      assigns.round,
      command,
      reason
    )
  end

  def submit(_, _), do: {:error, :incomplete_results}

  defp result(id, %{"outcome" => outcome, "strokes" => value}) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when outcome == "holed_out" and n in 1..@max_bigint ->
        %{round_entry_id: id, outcome: :holed_out, gross_strokes: n}

      {n, ""} when outcome == "picked_up" and n in 0..@max_bigint ->
        %{round_entry_id: id, outcome: :picked_up, strokes_taken: n}

      _ ->
        nil
    end
  end

  defp result(_, _), do: nil
end
