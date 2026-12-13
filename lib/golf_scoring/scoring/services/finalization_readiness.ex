defmodule GolfScoring.Scoring.Services.FinalizationReadiness do
  @moduledoc """
  Read-only Round finalization diagnostics for authorized event managers.

  A report is an observation, never authority for a transition. Writers must
  recheck current evidence under their own locks. Physical prizes are separate.
  """

  import Ecto.Query, only: [from: 2]

  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Competition.{CompetitionSideResult, Event, Round}
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.ScoreQuery
  alias GolfScoring.Scoring.Services.LoadStandardStandings

  @doc "Reports current Round, Side, query, result and certification blockers without exposing Mystery rules."
  def run(actor, event_id, round_id) do
    with_report(actor, event_id, round_id, fn _round, report -> {:ok, report} end)
  end

  @doc "Read related operations counts in the same authorized snapshot as the blockers."
  def with_report(actor, event_id, round_id, read) do
    LoadStandardStandings.with_combined_snapshot(actor, event_id, round_id, fn projection ->
      case Repo.get_by(Round, id: round_id, event_id: event_id) do
        nil ->
          {:error, :not_found_or_forbidden}

        round ->
          {:ok, report} = report(round, projection)
          read.(round, report)
      end
    end)
  end

  @doc "Reads display labels, expected versions and blockers in the same authorized snapshot."
  def operations(actor, event_id, round_id) do
    LoadStandardStandings.with_combined_snapshot(actor, event_id, round_id, fn projection ->
      case Repo.get_by(Round, id: round_id, event_id: event_id) do
        nil ->
          {:error, :not_found_or_forbidden}

        round ->
          {:ok, readiness} = report(round, projection)

          {:ok,
           Map.merge(readiness, %{
             round: round,
             event_state: Repo.get!(Event, event_id).state,
             admin?: ActiveEventRole.authorized?(actor.id, event_id, [:event_admin]),
             details: details(round.id, readiness.blockers)
           })}
      end
    end)
  end

  defp details(_, []), do: []

  defp details(round, blockers) do
    param = [Ecto.UUID.dump!(round)]

    members =
      Repo.query!(
        """
        SELECT e.id::text, p.first_name || ' ' || p.surname, m.competition_side_id::text
        FROM round_entries e JOIN players p ON p.id = e.player_id
        LEFT JOIN competition_side_memberships m ON m.round_entry_id = e.id
        WHERE e.round_id = $1 ORDER BY p.surname, p.first_name
        """,
        param
      ).rows

    names = Map.new(members, fn [id, name, _] -> {id, name} end)
    sides = Enum.group_by(members, &List.last/1, &Enum.at(&1, 1))

    holes =
      Repo.query!(
        "SELECT id::text, display_hole_number FROM round_holes WHERE round_id=$1",
        param
      ).rows
      |> Map.new(fn [id, n] -> {id, n} end)

    evidence =
      Repo.query!(
        """
        SELECT h.id::text, s.round_entry_id::text, h.round_hole_id::text, q.id::text
        FROM hole_results h JOIN scorecards s ON s.id=h.scorecard_id
        LEFT JOIN score_queries q ON q.hole_result_id=h.id AND q.status IN ('open','escalated')
        WHERE h.round_id=$1
        """,
        param
      ).rows
      |> Enum.flat_map(fn [id, entry, hole, query] ->
        label = {names[entry], holes[hole]}
        [{id, label}, {query, label}]
      end)
      |> Map.new()

    ids = for {:side_not_terminal, id} <- blockers, do: id

    results =
      Repo.all(from r in CompetitionSideResult, where: r.competition_side_id in ^ids)
      |> Map.new(&{&1.competition_side_id, &1})

    Enum.map(blockers, fn
      {:missing_hole_result, entry, hole} ->
        {:missing_hole_result, {names[entry], holes[hole]}, nil}

      {:verification_required, id, _} ->
        {:verification_required, evidence[id], nil}

      {:open_score_query, id} ->
        {:open_score_query, evidence[id], nil}

      {kind, id} ->
        {kind, Map.get(sides, id, []) |> Enum.join(" / "),
         if(kind == :side_not_terminal, do: results[id])}

      kind ->
        {kind, nil, nil}
    end)
  end

  @doc "Rechecks one Side under the lifecycle writer's locks. Unrelated sides may still be playing."
  def check_locked_side(event, round, side, state) do
    with false <- open_side_query?(round, side.id),
         [] <- side_blockers(round, side.id),
         {:ok,
          %{
            standard: [%{holes_completed: 18} = standard],
            mystery: [%{holes_completed: 18} = mystery],
            pending_message: nil
          }, [projection]} <-
           LoadStandardStandings.locked_side(event, round, side, state),
         [] <- side_evidence(projection, current_certifications(round)) do
      {:ok, %{standard: standard.subtotal, mystery: mystery.subtotal}}
    else
      _ -> {:error, :side_not_ready}
    end
  end

  defp open_side_query?(round, side) do
    Repo.query!(
      """
      SELECT 1 FROM score_queries q
      JOIN scorecards sc ON sc.id = q.scorecard_id
      JOIN competition_side_memberships m ON m.round_entry_id = sc.round_entry_id
      WHERE q.round_id = $1 AND m.competition_side_id = $2 AND q.status IN ('open','escalated')
      LIMIT 1
      """,
      [Ecto.UUID.dump!(round), Ecto.UUID.dump!(side)]
    ).num_rows > 0
  end

  @doc false
  def report_locked(round), do: report(round, LoadStandardStandings.locked_round(round))

  defp report(round, projection) do
    blockers =
      if(round.state == :scoring_closed, do: [], else: [:scoring_not_closed]) ++
        query_blockers(round.id) ++
        side_blockers(round.id, nil) ++ projection_blockers(projection, round.id)

    {:ok, %{ready?: blockers == [], blockers: Enum.sort(blockers)}}
  end

  defp query_blockers(round) do
    Repo.all(
      from q in ScoreQuery,
        where: q.round_id == ^round and q.status in ^ScoreQuery.unresolved_statuses(),
        select: q.id
    )
    |> Enum.map(&{:open_score_query, &1})
  end

  defp side_blockers(round, side) do
    rows =
      Repo.query!(
        """
        SELECT s.id::text, sr.state, retirement.id IS NOT NULL,
               bool_or(e.registration_status IN ('expected','checked_in')
                       AND e.participation_status IN ('not_started','active','completed')),
               bool_or(e.participation_status = 'disqualified' OR
                       e.registration_status NOT IN ('expected','checked_in')),
               bool_or(sc.state = 'review_required')
        FROM competition_sides s
        JOIN round_competitions c ON c.id = s.round_competition_id AND c.is_primary
        LEFT JOIN competition_side_results sr ON sr.competition_side_id = s.id
        LEFT JOIN competition_side_retirements retirement ON retirement.competition_side_id = s.id
        LEFT JOIN competition_side_memberships m ON m.competition_side_id = s.id
        LEFT JOIN round_entries e ON e.id = m.round_entry_id
        LEFT JOIN scorecards sc ON sc.round_entry_id = e.id
        WHERE s.round_id = $1::uuid AND ($2::uuid IS NULL OR s.id = $2)
        GROUP BY s.id, sr.state, retirement.id
        """,
        [Ecto.UUID.dump!(round), side && Ecto.UUID.dump!(side)]
      ).rows

    case rows do
      [] -> [:missing_competition_sides]
      _ -> Enum.flat_map(rows, &side_status(&1, is_nil(side)))
    end
  end

  defp side_status([id, state, retired, eligible, disputed, review], require_terminal?) do
    # Accepted retirement alone does not prove administrative closure (GLS-84).
    for {true, code} <- [
          {retired, :retirement_closure_required},
          {require_terminal? and state not in ["excluded", "finalized"], :side_not_terminal},
          {state != "excluded" and (eligible != true or disputed == true),
           :eligibility_unresolved},
          {review, :scorecard_under_review}
        ],
        do: {code, id}
  end

  defp projection_blockers({:error, _}, _round), do: [:standings_not_reproducible]

  defp projection_blockers({:ok, board, sides}, round) do
    certified = current_certifications(round)
    required = Enum.reject(sides, &(&1.side_result.state == :excluded))
    pending = if board.pending_message, do: [:mystery_reveal_pending], else: []

    pending ++ Enum.flat_map(required, &side_evidence(&1, certified))
  end

  defp side_evidence(side, certified) do
    for hole <- side.holes,
        member <- hole.members,
        blocker <- missing_evidence(member, certified),
        do: blocker
  end

  defp current_certifications(round) do
    Repo.query!(
      """
      SELECT v.hole_result_id::text, v.hole_result_revision, v.subject_round_entry_id::text
      FROM score_verifications v
      JOIN hole_results h ON h.id = v.hole_result_id AND h.revision = v.hole_result_revision
        AND h.scorecard_id = v.scorecard_id AND h.round_id = v.round_id
      JOIN round_entries e ON e.id = v.subject_round_entry_id AND e.playing_group_id = v.playing_group_id
      WHERE v.round_id = $1::uuid AND v.status IN ('verified','overridden')
      """,
      [Ecto.UUID.dump!(round)]
    ).rows
    |> MapSet.new()
  end

  defp missing_evidence(%{status: :excluded}, _), do: []

  defp missing_evidence(%{status: :pending} = member, _),
    do: [{:missing_hole_result, member.round_entry_id, member.round_hole_id}]

  defp missing_evidence(%{status: :recorded} = member, certified) do
    if MapSet.member?(certified, [member.hole_result_id, member.revision, member.round_entry_id]),
      do: [],
      else: [{:verification_required, member.hole_result_id, member.revision}]
  end
end
