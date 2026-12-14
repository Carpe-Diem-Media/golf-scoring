defmodule GolfScoringWeb.Admin.TeeScorecard do
  @moduledoc "Form values and validation for the organiser scorecard editor."

  alias GolfScoringWeb.Admin.InputParsing

  def from_profile(profile, marker) do
    rows =
      Map.new(profile.hole_ratings, fn hole ->
        {hole.course_hole_id,
         %{
           "par" => to_string(hole.par),
           "stroke_index" => to_string(hole.stroke_index),
           "distance_m" => to_string(hole.distance_m),
           "plus_stroke_order" => to_string(hole.plus_stroke_order)
         }}
      end)

    %{
      "marker" => marker,
      "rating_label" => profile.rating_label,
      "course_rating" => Decimal.to_string(profile.course_rating, :normal),
      "slope_rating" => to_string(profile.slope_rating),
      "hole_ratings" => rows
    }
  end

  def row(params, hole), do: get_in(params, ["hole_ratings", hole.id]) || %{}

  def par(holes, params) do
    Enum.sum_by(holes, fn hole ->
      case InputParsing.parse_positive_integer(row(params, hole)["par"]) do
        {:ok, n} when n in 3..7 -> n
        _ -> 0
      end
    end)
  end

  def allocation(holes, params) do
    indexes = Enum.map(holes, fn hole -> row(params, hole)["stroke_index"] end)
    used = Enum.reject(indexes, &(&1 in [nil, ""]))
    duplicates = for {value, count} <- Enum.frequencies(used), count > 1, do: value
    missing = if length(holes) == 18, do: Enum.map(1..18, &to_string/1) -- used, else: []
    %{duplicates: duplicates, missing: missing}
  end

  def parse(holes, params) do
    marker = String.trim(params["marker"] || "")
    label = String.trim(params["rating_label"] || "")

    with true <- marker != "" and label != "" and holes != [],
         {:ok, slope} when slope in 55..155 <-
           InputParsing.parse_positive_integer(params["slope_rating"]),
         {:ok, rating} <- InputParsing.parse_decimal(params["course_rating"]),
         true <- Decimal.positive?(rating) and is_integer(rating.coef),
         {:ok, rows} <- parse_rows(holes, params),
         :ok <- validate_indexes(rows) do
      {:ok, marker,
       %{
         rating_label: label,
         course_rating: rating,
         slope_rating: slope,
         total_par: Enum.sum_by(rows, & &1.par),
         hole_ratings: rows
       }}
    else
      {:error, :indexes} ->
        {:error, "Use each stroke index from 1 to 18 exactly once."}

      {:error, :holes} ->
        {:error,
         "Check each hole’s par and stroke index. Distances must be positive whole metres."}

      _ ->
        {:error,
         "Enter a tee marker, profile name, positive course rating and slope from 55 to 155."}
    end
  end

  defp parse_rows(holes, params) do
    Enum.reduce_while(holes, {:ok, []}, fn hole, {:ok, rows} ->
      case parse_row(hole.id, row(params, hole)) do
        {:ok, rating} -> {:cont, {:ok, [rating | rows]}}
        _ -> {:halt, {:error, :holes}}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      error -> error
    end
  end

  defp parse_row(id, values) do
    with {:ok, par} when par in 3..7 <- InputParsing.parse_positive_integer(values["par"]),
         {:ok, index} <- InputParsing.parse_positive_integer(values["stroke_index"]),
         {:ok, distance} <- InputParsing.parse_optional_positive_integer(values["distance_m"]),
         {:ok, plus} <- InputParsing.parse_optional_positive_integer(values["plus_stroke_order"]) do
      {:ok,
       %{
         course_hole_id: id,
         par: par,
         stroke_index: index,
         distance_m: distance,
         plus_stroke_order: plus
       }}
    else
      _ -> :error
    end
  end

  defp validate_indexes(rows) when length(rows) == 18 do
    if Enum.sort(Enum.map(rows, & &1.stroke_index)) == Enum.to_list(1..18),
      do: :ok,
      else: {:error, :indexes}
  end

  defp validate_indexes(_), do: :ok
end
