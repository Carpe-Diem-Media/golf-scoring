defmodule GolfScoring.Scoring.Services.LoadStandardStandings do
  @moduledoc """
  Internal Standard and combined standings derived from one read-only PostgreSQL snapshot.

  The caller of `run/3` is responsible for authorization. Only the Round state determines official status.
  """

  import Ecto.Query, only: [from: 2]

  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.StaffUser

  alias GolfScoring.Competition.{
    CompetitionSideMembership,
    EntryNames,
    MysteryHoleRule,
    MysteryReveal,
    Player,
    Round,
    RoundCompetition,
    RoundEntry,
    ScoringTrack
  }

  alias GolfScoring.Repo
  alias GolfScoring.Scoring.Services.{Leaderboard, LoadSideHolePoints, LoadStandardSideHoles}

  @doc "Loads standings for the scoped locked Standard track."
  def run(event_id, round_id, scoring_track_id) do
    with {:ok, event} <- Ecto.UUID.dump(event_id),
         {:ok, round} <- Ecto.UUID.dump(round_id),
         {:ok, track} <- Ecto.UUID.dump(scoring_track_id),
         false <- Repo.in_transaction?() do
      run_transaction(event_id, round_id, event, round, track)
    else
      :error -> {:error, :invalid_scope}
      true -> {:error, :outer_transaction_required}
    end
  end

  @doc "Loads standings for staff with an active Event administration role."
  def run_for_staff(actor, event_id, round_id, scoring_track_id) do
    with {:ok, track} <- Ecto.UUID.dump(scoring_track_id),
         {:ok, board} <- staff_read(actor, event_id, round_id, track) do
      {:ok, board.rows}
    else
      :error -> {:error, :invalid_scope}
      error -> error
    end
  end

  def standard_board_for_staff(actor, event_id, round_id, scoring_track_id) do
    case Ecto.UUID.dump(scoring_track_id) do
      {:ok, track} -> staff_read(actor, event_id, round_id, {:board, track})
      :error -> {:error, :invalid_scope}
    end
  end

  @doc "Loads both locked tracks for authorized staff from a single snapshot."
  def run_both_for_staff(actor, event_id, round_id) do
    read_boards(actor, event_id, round_id, &{:ok, &1})
  end

  def leaderboard_snapshot_for_staff(actor, event_id, round_id) do
    read_boards(actor, event_id, round_id, fn board ->
      {:ok, %{board: board, side_labels: side_labels(event_id, round_id)}}
    end)
  end

  defp read_boards(actor, event_id, round_id, render) do
    with_combined_snapshot(actor, event_id, round_id, fn
      {:ok, board, _sides} ->
        official? = Repo.get!(Round, round_id).state == :finalized

        render.(%{
          standard: label_rows(board.standard, official?),
          mystery: label_rows(board.mystery, official?),
          pending_message: board.pending_message,
          official?: official?
        })

      error ->
        error
    end)
  end

  @doc "Evaluates an internal staff read against the same snapshot as both track projections."
  def with_combined_snapshot(actor, event_id, round_id, read) when is_function(read, 1),
    do: staff_read(actor, event_id, round_id, {:both, read})

  defp staff_read(actor, event_id, round_id, track) do
    with %StaffUser{id: actor_id} <- actor,
         {:ok, _} <- Ecto.UUID.dump(actor_id),
         {:ok, event} <- Ecto.UUID.dump(event_id),
         {:ok, round} <- Ecto.UUID.dump(round_id),
         false <- Repo.in_transaction?() do
      staff_transaction(actor_id, event_id, round_id, event, round, track)
    else
      true -> {:error, :outer_transaction_required}
      _ -> {:error, :invalid_scope}
    end
  end

  defp staff_transaction(actor_id, event_id, round_id, event, round, track) do
    case Repo.transaction(fn ->
           staff_snapshot(actor_id, event_id, round_id, event, round, track)
         end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp staff_snapshot(actor_id, event_id, round_id, event, round, track) do
    Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")

    if ActiveEventRole.authorized?(actor_id, event_id, [:event_admin, :competition_manager]) do
      projection(event_id, round_id, event, round, track)
    else
      {:error, :not_found_or_forbidden}
    end
  end

  # Keep display names inside the authorized staff snapshot and out of scoring projections.
  defp side_labels(event, round) do
    Repo.all(
      from m in CompetitionSideMembership,
        join: e in RoundEntry,
        on: e.id == m.round_entry_id and e.round_id == m.round_id,
        join: p in Player,
        on: p.id == e.player_id,
        where: e.event_id == ^event and e.round_id == ^round,
        order_by: [p.surname, p.first_name, e.id],
        select: %{
          id: e.id,
          side: m.competition_side_id,
          name: fragment("? || ' ' || ?", p.first_name, p.surname)
        }
    )
    |> EntryNames.distinguish()
    |> Enum.group_by(& &1.side, & &1.name)
    |> Map.new(fn {side, names} -> {side, Enum.join(names, " & ")} end)
  end

  defp run_transaction(event_id, round_id, event, round, track) do
    case Repo.transaction(fn -> snapshot(event_id, round_id, event, round, track) end) do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  defp snapshot(event_id, round_id, event, round, track_id) do
    Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY")

    with {:ok, board} <- projection(event_id, round_id, event, round, track_id),
         do: {:ok, board.rows}
  end

  @doc false
  def locked_round(round) do
    true = Repo.in_transaction?()

    combined(
      round.event_id,
      round.id,
      Ecto.UUID.dump!(round.event_id),
      Ecto.UUID.dump!(round.id),
      &LoadSideHolePoints.run_locked/3
    )
  end

  defp combined(event_id, round_id, event, round, loader) do
    with {:ok, standard, mystery} <- locked_tracks(event_id, round_id),
         {:ok, sides} <- load_sides(round, standard.round_competition_id),
         {:ok, mapping} <- load_mapping(event, round),
         {:ok, projections} <- project_sides(sides, event_id, round_id, loader) do
      project_tracks(standard, mystery, projections, mapping)
    end
  end

  @doc "Derives both tracks for the one locked primary competition Side inside a writer."
  def locked_side(event_id, round_id, side, state) do
    with {:ok, standard, mystery} <- locked_tracks(event_id, round_id),
         true <- standard.round_competition_id == side.round_competition_id,
         {:ok, mapping} <- load_mapping(Ecto.UUID.dump!(event_id), Ecto.UUID.dump!(round_id)),
         {:ok, points} <- LoadSideHolePoints.run_locked(event_id, round_id, side.id),
         {:ok, holes} <- LoadStandardSideHoles.project(points) do
      projection = %{side_id: side.id, side_result: %{state: state}, holes: holes}
      project_tracks(standard, mystery, [projection], mapping)
    end
  end

  defp project_tracks(standard, mystery, projections, mapping) do
    with {:ok, rows} <- Leaderboard.project(standard, projections, mapping),
         {rules, reveals} <- mystery_evidence(mystery),
         {:ok, result} <-
           Leaderboard.project_mystery(mystery, projections, mapping, rules, reveals) do
      {:ok, %{standard: rows, mystery: result.rows, pending_message: result.pending_message},
       projections}
    end
  end

  defp projection(event_id, round_id, event, round, {:both, read}) do
    read.(combined(event_id, round_id, event, round, &LoadSideHolePoints.run_in_snapshot/3))
  end

  defp projection(event_id, round_id, event, round, {:board, track}) do
    with {:ok, board} <- projection(event_id, round_id, event, round, track) do
      {:ok, Map.put(board, :side_labels, side_labels(event_id, round_id))}
    end
  end

  defp projection(event_id, round_id, event, round, track_id) do
    with {:ok, competition, track, official?} <- load_track(event, round, track_id),
         {:ok, sides} <- load_sides(round, competition),
         {:ok, mapping} <- load_mapping(event, round),
         {:ok, projections} <-
           project_sides(sides, event_id, round_id, &LoadSideHolePoints.run_in_snapshot/3),
         {:ok, rows} <- Leaderboard.project(track, projections, mapping) do
      {:ok, %{rows: label_rows(rows, official?), official?: official?}}
    end
  end

  defp label_rows(rows, false), do: rows

  defp label_rows(rows, true) do
    Enum.map(rows, fn
      %{display_status: :provisional} = row -> %{row | display_status: :official}
      row -> row
    end)
  end

  defp locked_tracks(event_id, round_id) do
    tracks =
      Repo.all(
        from t in ScoringTrack,
          join: c in RoundCompetition,
          on: c.id == t.round_competition_id,
          where:
            t.event_id == ^event_id and t.round_id == ^round_id and
              c.event_id == ^event_id and c.round_id == ^round_id and c.is_primary and
              c.solo_normalization_policy_identifier == "companion_max_p_minus_one_v1" and
              t.configuration_state == :locked,
          order_by: [asc: t.is_primary]
      )

    case tracks do
      [
        %ScoringTrack{
          track_type: :standard_better_ball,
          is_primary: false,
          visibility_policy_identifier: "leaderboard_v1",
          round_competition_id: id
        } = standard,
        %ScoringTrack{
          track_type: :mystery,
          is_primary: true,
          visibility_policy_identifier: "staff_only_v1",
          round_competition_id: id
        } = mystery
      ] ->
        {:ok, standard, mystery}

      _ ->
        {:error, :invalid_scope}
    end
  end

  defp mystery_evidence(track) do
    {rules, reveals} =
      Repo.all(
        from rule in MysteryHoleRule,
          left_join: reveal in MysteryReveal,
          on: reveal.mystery_hole_rule_id == rule.id,
          where: rule.scoring_track_id == ^track.id and rule.round_id == ^track.round_id,
          select: {rule, reveal}
      )
      |> Enum.unzip()

    {rules, Enum.reject(reveals, &is_nil/1)}
  end

  defp load_track(event, round, track) do
    rows =
      Repo.query!(
        """
        SELECT rc.id::text, st.track_type, st.configuration_state,
               st.visibility_policy_identifier, st.aggregation_policy_identifier,
               st.tie_break_policy_identifier, r.state
        FROM scoring_tracks st
        JOIN rounds r ON r.id = st.round_id AND r.event_id = st.event_id
        JOIN round_competitions rc ON rc.id = st.round_competition_id
          AND rc.round_id = r.id AND rc.event_id = r.event_id
        WHERE st.id = $3::uuid AND st.event_id = $1::uuid AND st.round_id = $2::uuid
        """,
        [event, round, track]
      ).rows

    case rows do
      [
        [
          competition,
          "standard_better_ball",
          "locked",
          "leaderboard_v1",
          "standard_better_ball_v1",
          "standard_countback_v1",
          state
        ]
      ] ->
        {:ok, competition,
         %{
           track_type: :standard_better_ball,
           configuration_state: :locked,
           aggregation_policy_identifier: "standard_better_ball_v1",
           tie_break_policy_identifier: "standard_countback_v1"
         }, state == "finalized"}

      _ ->
        {:error, :invalid_scope}
    end
  end

  defp load_sides(round, competition) do
    {:ok, competition_id} = Ecto.UUID.dump(competition)

    rows =
      Repo.query!(
        """
        SELECT s.id::text, s.round_id::text, sr.id::text, sr.state
        FROM competition_sides s
        LEFT JOIN competition_side_results sr ON sr.competition_side_id = s.id
        WHERE s.round_competition_id = $1::uuid
        ORDER BY s.id
        """,
        [competition_id]
      ).rows

    {:ok, round_id} = Ecto.UUID.load(round)

    with true <- length(rows) == length(Enum.uniq_by(rows, &hd/1)),
         {:ok, sides} <- decode_sides(rows, round_id) do
      {:ok, sides}
    else
      _ -> {:error, :inconsistent_evidence}
    end
  end

  defp decode_sides(rows, round_id) do
    Enum.reduce_while(rows, {:ok, []}, fn
      [side, ^round_id, result, state], {:ok, sides} when is_binary(result) ->
        case result_state(state) do
          {:ok, state} -> {:cont, {:ok, [%{side_id: side, side_result: %{state: state}} | sides]}}
          :error -> {:halt, :error}
        end

      _, _ ->
        {:halt, :error}
    end)
    |> case do
      {:ok, sides} -> {:ok, Enum.sort_by(sides, & &1.side_id)}
      :error -> :error
    end
  end

  defp result_state("provisional"), do: {:ok, :provisional}
  defp result_state("review_required"), do: {:ok, :review_required}
  defp result_state("ready_to_finalize"), do: {:ok, :ready_to_finalize}
  defp result_state("finalized"), do: {:ok, :finalized}
  defp result_state("excluded"), do: {:ok, :excluded}
  defp result_state(_), do: :error

  defp load_mapping(event, round) do
    rows =
      Repo.query!(
        """
        SELECT rh.id::text, ch.hole_number
        FROM round_holes rh
        JOIN rounds r ON r.id = rh.round_id AND r.course_id = rh.course_id
        LEFT JOIN course_holes ch ON ch.id = rh.course_hole_id AND ch.course_id = rh.course_id
        WHERE r.id = $2::uuid AND r.event_id = $1::uuid
        """,
        [event, round]
      ).rows

    mapping = Map.new(rows, fn [id, number] -> {id, number} end)

    if length(rows) == 18 and map_size(mapping) == 18 and
         Enum.sort(Map.values(mapping)) == Enum.to_list(1..18) do
      {:ok, mapping}
    else
      {:error, :inconsistent_evidence}
    end
  end

  defp project_sides(sides, event_id, round_id, loader) do
    Enum.reduce_while(sides, {:ok, []}, fn side, {:ok, acc} ->
      with {:ok, points} <- loader.(event_id, round_id, side.side_id),
           {:ok, holes} <- LoadStandardSideHoles.project(points) do
        {:cont, {:ok, [Map.put(side, :holes, holes) | acc]}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, projections} -> {:ok, Enum.reverse(projections)}
      error -> error
    end
  end
end
