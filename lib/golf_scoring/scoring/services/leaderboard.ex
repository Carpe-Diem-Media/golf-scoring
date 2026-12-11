defmodule GolfScoring.Scoring.Services.Leaderboard do
  @moduledoc """
  Pure provisional Standard and Mystery standings from Side-hole projections.

  The caller owns authorization, snapshot consistency and the physical-hole mapping.
  Positions do not certify competition eligibility or finality.
  """

  alias GolfScoring.Competition.{MysteryHoleRule, MysteryReveal, ScoringTrack}
  alias GolfScoring.Scoring.Calculators.{Countback, MysteryAggregation, SoloNormalization}
  alias GolfScoring.Scoring.Services.LoadStandardSideHoles

  @states [:provisional, :review_required, :ready_to_finalize, :finalized, :excluded]

  @doc "Projects an allowlisted standings list, or rejects inconsistent inputs."
  def project(track, sides, mapping) when is_list(sides) and is_map(mapping) do
    if valid_track?(track) and valid_mapping?(mapping),
      do: standings(sides, mapping, []),
      else: {:error, :inconsistent_evidence}
  end

  def project(_, _, _), do: {:error, :inconsistent_evidence}

  @doc """
  Projects Mystery standings from the authorized snapshot's complete rule list,
  terminal reveal records and individual Side-hole points. The caller supplies
  all three from the same snapshot, never from browser parameters.
  """
  def project_mystery(
        %ScoringTrack{
          track_type: :mystery,
          configuration_state: :locked,
          aggregation_policy_identifier: "mystery_v1",
          tie_break_policy_identifier: "mystery_holes_then_countback_v1"
        } = track,
        sides,
        mapping,
        rules,
        reveals
      )
      when is_list(sides) and is_map(mapping) and is_list(rules) and rules != [] and
             is_list(reveals) do
    with true <- valid_mapping?(mapping),
         true <- Enum.all?(rules, &scoped_rule?(&1, track, mapping)),
         true <- length(Enum.uniq_by(rules, & &1.round_hole_id)) == length(rules),
         true <- length(Enum.uniq_by(rules, & &1.id)) == length(rules),
         true <- Enum.all?(reveals, &valid_reveal?/1),
         schedule <- mystery_schedule(rules, reveals),
         {:ok, projected} <- mystery_sides(sides, schedule),
         {:ok, rows} <- standings(projected, mapping, Map.keys(schedule)) do
      pending = if :hidden in Map.values(schedule), do: "Mystery result pending…"
      {:ok, %{pending_message: pending, rows: rows}}
    else
      _ -> {:error, :inconsistent_evidence}
    end
  end

  def project_mystery(_, _, _, _, _), do: {:error, :inconsistent_evidence}

  defp scoped_rule?(
         %MysteryHoleRule{
           id: id,
           round_id: round,
           scoring_track_id: track,
           round_hole_id: hole,
           rule: rule
         },
         %{id: track, round_id: round},
         mapping
       ) do
    is_binary(id) and id != "" and is_binary(track) and is_binary(round) and
      Map.has_key?(mapping, hole) and rule in [:best, :worst, :both]
  end

  defp scoped_rule?(_, _, _), do: false

  defp valid_reveal?(%MysteryReveal{id: id, mystery_hole_rule_id: rule}),
    do: is_binary(id) and id != "" and is_binary(rule) and rule != ""

  defp valid_reveal?(_), do: false

  defp mystery_schedule(rules, reveals) do
    revealed = MapSet.new(reveals, & &1.mystery_hole_rule_id)

    Map.new(rules, fn rule ->
      {rule.round_hole_id, if(MapSet.member?(revealed, rule.id), do: rule.rule, else: :hidden)}
    end)
  end

  defp mystery_sides(sides, schedule) do
    Enum.reduce_while(sides, {:ok, []}, fn side, {:ok, acc} ->
      with %{holes: points} <- side,
           {:ok, holes} <- LoadStandardSideHoles.project(points) do
        projected = Enum.map(holes, &mystery_hole(&1, Map.get(schedule, &1.round_hole_id)))
        {:cont, {:ok, [%{side | holes: projected} | acc]}}
      else
        _ -> {:halt, :error}
      end
    end)
  end

  defp mystery_hole(%{status: :computed} = hole, :hidden),
    do: %{hole | status: :pending, points: nil}

  defp mystery_hole(hole, nil), do: hole

  defp mystery_hole(%{status: :computed} = hole, rule) do
    points = for %{status: :recorded, points: p} <- hole.members, do: p

    contributors =
      case points do
        [solo] ->
          {:ok, normalized} = SoloNormalization.normalize(solo)
          normalized.normalized_contributors

        pair ->
          pair
      end

    {:ok, %{mystery_points: value}} = MysteryAggregation.calculate(contributors, rule)
    %{hole | points: value}
  end

  defp mystery_hole(hole, _rule), do: hole

  defp standings(sides, mapping, mystery_ids) do
    with {:ok, rows} <- collect(sides, mapping),
         true <- length(Enum.uniq_by(rows, & &1.side_id)) == length(rows) do
      {:ok, rank(rows, mystery_ids)}
    else
      _ -> {:error, :inconsistent_evidence}
    end
  end

  defp valid_track?(%{
         track_type: :standard_better_ball,
         configuration_state: :locked,
         aggregation_policy_identifier: "standard_better_ball_v1",
         tie_break_policy_identifier: "standard_countback_v1"
       }),
       do: true

  defp valid_track?(_), do: false

  defp valid_mapping?(mapping) do
    map_size(mapping) == 18 and Enum.all?(Map.keys(mapping), &(is_binary(&1) and &1 != "")) and
      Enum.sort(Map.values(mapping)) == Enum.to_list(1..18)
  end

  defp collect(sides, mapping) do
    Enum.reduce_while(sides, {:ok, []}, fn side, {:ok, rows} ->
      case row(side, mapping) do
        {:ok, row} -> {:cont, {:ok, [row | rows]}}
        :error -> {:halt, :error}
      end
    end)
  end

  defp row(%{side_id: id, side_result: %{state: state}, holes: holes}, mapping)
       when is_binary(id) and id != "" and state in @states and is_list(holes) do
    if valid_schedule?(holes, mapping) do
      computed = Enum.filter(holes, &(&1.status == :computed))
      safe_holes = Enum.map(holes, &Map.take(&1, [:round_hole_id, :status, :points]))

      {:ok,
       %{
         side_id: id,
         subtotal: Enum.sum(Enum.map(computed, & &1.points)),
         holes_completed: length(computed),
         side_result_state: state,
         holes: safe_holes,
         rankable:
           state != :excluded and computed != [] and
             Enum.all?(holes, &(&1.status != :not_computable)),
         mapping: mapping
       }}
    else
      :error
    end
  end

  defp row(_, _), do: :error

  defp valid_schedule?(holes, mapping) do
    length(holes) == 18 and Enum.all?(holes, &valid_hole?/1) and
      Enum.map(holes, & &1.play_index) == Enum.to_list(0..17) and
      MapSet.new(Enum.map(holes, & &1.round_hole_id)) == MapSet.new(Map.keys(mapping))
  end

  defp valid_hole?(%{play_index: index, round_hole_id: id, status: :computed, points: points}),
    do: is_integer(index) and is_binary(id) and id != "" and is_integer(points) and points >= 0

  defp valid_hole?(%{play_index: index, round_hole_id: id, status: status, points: nil})
       when status in [:pending, :not_computable],
       do: is_integer(index) and is_binary(id) and id != ""

  defp valid_hole?(_), do: false

  defp rank(rows, mystery_ids) do
    {eligible, unranked} = Enum.split_with(rows, & &1.rankable)
    groups = eligible |> Enum.group_by(& &1.subtotal) |> Enum.sort_by(fn {total, _} -> -total end)

    {ranked, _} =
      Enum.map_reduce(groups, 1, fn {_total, group}, position ->
        {rank_group(group, position, mystery_ids), position + length(group)}
      end)

    Enum.flat_map(ranked, & &1) ++
      (unranked |> Enum.sort_by(& &1.side_id) |> Enum.map(&finish(&1, nil)))
  end

  defp rank_group(group, position, mystery_ids) do
    if length(group) > 1 and Enum.all?(group, &(&1.holes_completed == 18)) do
      group
      |> Enum.map(fn row -> {countback(row, mystery_ids), row} end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.sort_by(&elem(&1, 0), :desc)
      |> Enum.map_reduce(position, fn {_key, tied}, place ->
        {tied |> Enum.sort_by(& &1.side_id) |> Enum.map(&finish(&1, place)), place + length(tied)}
      end)
      |> elem(0)
      |> List.flatten()
    else
      group |> Enum.sort_by(& &1.side_id) |> Enum.map(&finish(&1, position))
    end
  end

  defp countback(row, mystery_ids) do
    contributions =
      Enum.map(row.holes, fn hole ->
        %{
          physical_hole_number: Map.fetch!(row.mapping, hole.round_hole_id),
          points: hole.points,
          mystery_hole?: hole.round_hole_id in mystery_ids
        }
      end)

    policy = if mystery_ids == [], do: :standard_countback, else: :mystery_holes_then_countback
    {:ok, %{tie_break_key: key}} = Countback.calculate(contributions, policy)
    key
  end

  defp finish(row, position) do
    row
    |> Map.take([:side_id, :subtotal, :holes_completed])
    |> Map.put(:position, position)
    |> Map.put(:display_status, display_status(row))
  end

  defp display_status(%{side_result_state: :review_required}), do: :under_review
  defp display_status(%{rankable: false}), do: :unranked
  defp display_status(_), do: :provisional
end
