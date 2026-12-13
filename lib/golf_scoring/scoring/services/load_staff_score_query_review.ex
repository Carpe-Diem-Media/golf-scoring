defmodule GolfScoring.Scoring.Services.LoadStaffScoreQueryReview do
  @moduledoc false

  alias GolfScoring.Accounts.StaffUser
  alias GolfScoring.Competition.EntryNames
  alias GolfScoring.Competition.StartingPositionLabel
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.ScoreQuery

  @scope """
  WHERE r.id = $3::uuid AND r.event_id = $2::uuid
    AND EXISTS (SELECT 1 FROM event_staff_assignments a
                WHERE a.staff_user_id = staff.id AND a.event_id = r.event_id
                  AND a.status = 'active' AND a.role IN ('event_admin', 'competition_manager'))
  """

  # Count names across the round, even when only one of the players has a query on this page.
  @roster """
  SELECT e.id, e.playing_group_id, p.first_name || ' ' || p.surname AS player_name,
         CASE WHEN count(*) OVER (PARTITION BY p.first_name || ' ' || p.surname) > 1
              THEN e.id::text END AS duplicate_entry_id
  FROM round_entries e JOIN players p ON p.id = e.player_id
  WHERE e.round_id = $3::uuid
  """

  @sql """
  SELECT (SELECT count(*) FROM score_queries blocked
          WHERE blocked.round_id = r.id AND blocked.status = ANY($7::text[])),
         page.id::text, page.status, page.reason, page.hole_result_revision,
         page.current_revision, page.verification_status, page.historical_status,
         page.resolution_reason, page.resolved_at, page.resolved_by_staff_user_id::text,
         page.resolved_by_round_entry_id::text, page.hole_result_id::text,
         page.scorecard_id::text, page.inserted_at, page.player_name, page.duplicate_entry_id, page.playing_group_id::text,
         page.display_hole_number, page.play_order, page.current_outcome, page.current_gross_strokes,
         page.original_gross_strokes, page.new_gross_strokes
  FROM rounds r
  JOIN staff_users staff ON staff.id = $1::uuid AND staff.status = 'active'
  LEFT JOIN LATERAL (
    SELECT q.id, q.status, q.reason, q.hole_result_revision, hr.revision AS current_revision,
           current_v.status AS verification_status,
           (SELECT old.status FROM score_verifications old
            WHERE old.hole_result_id = hr.id AND old.hole_result_revision < hr.revision
            ORDER BY old.hole_result_revision DESC LIMIT 1) AS historical_status,
           q.resolution_reason, q.resolved_at, q.resolved_by_staff_user_id,
           q.resolved_by_round_entry_id, q.hole_result_id, q.scorecard_id, q.inserted_at,
           entry.player_name, entry.duplicate_entry_id, entry.playing_group_id,
           hole.display_hole_number, hole.play_order, hr.outcome AS current_outcome,
           hr.gross_strokes AS current_gross_strokes,
           revision.original_gross_strokes, revision.new_gross_strokes
    FROM (
      SELECT * FROM score_queries candidate
      WHERE candidate.round_id = r.id
        AND (NOT $8::boolean OR candidate.status = ANY($7::text[]))
        AND ($4::timestamp IS NULL OR (candidate.inserted_at, candidate.id) < ($4::timestamp, $5::uuid))
      ORDER BY candidate.inserted_at DESC, candidate.id DESC
      LIMIT $6
    ) q
    JOIN hole_results hr ON hr.id = q.hole_result_id AND hr.round_id = r.id
    JOIN scorecards card ON card.id = hr.scorecard_id AND card.id = q.scorecard_id AND card.round_id = r.id
    JOIN (#{@roster}) entry ON entry.id = card.round_entry_id
    JOIN round_holes hole ON hole.id = hr.round_hole_id AND hole.round_id = r.id
    LEFT JOIN score_revisions revision ON revision.source_query_id = q.id AND revision.hole_result_id = hr.id
      AND revision.original_revision = q.hole_result_revision
    LEFT JOIN score_verifications current_v ON current_v.hole_result_id = hr.id
      AND current_v.hole_result_revision = hr.revision
  ) page ON true
  #{@scope}
  ORDER BY page.inserted_at DESC, page.id DESC
  """

  def run(%StaffUser{id: staff_id}, event_id, round_id, opts) do
    with {:ok, staff_id} <- Ecto.UUID.cast(staff_id),
         {:ok, event_id} <- Ecto.UUID.cast(event_id),
         {:ok, round_id} <- Ecto.UUID.cast(round_id),
         {:ok, limit, cursor_time, cursor_id, blockers_only} <- options(opts) do
      statuses = Enum.map(ScoreQuery.unresolved_statuses(), &Atom.to_string/1)

      params = [
        uuid(staff_id),
        uuid(event_id),
        uuid(round_id),
        cursor_time,
        cursor_id,
        limit + 1,
        statuses,
        blockers_only
      ]

      case Repo.query!(@sql, params).rows do
        [] -> {:error, :not_found_or_forbidden}
        [[count, nil | _]] -> {:ok, %{items: [], next_cursor: nil, blocker_count: count}}
        [[count | _] | _] = rows -> page(rows, limit, count)
      end
    else
      _ -> {:error, :invalid_input}
    end
  end

  def run(_, _, _, _), do: {:error, :invalid_input}

  def scores(%StaffUser{id: staff}, event, round, hole)
      when is_integer(hole) and hole in 1..2_147_483_647 do
    with {:ok, staff} <- Ecto.UUID.dump(staff),
         {:ok, event} <- Ecto.UUID.dump(event),
         {:ok, round} <- Ecto.UUID.dump(round) do
      rows =
        Repo.query!(
          """
          SELECT hr.id::text, hr.revision, e.player_name, e.duplicate_entry_id,
                 start.display_hole_number, g.starting_position, hr.outcome, hr.gross_strokes
          FROM rounds r
          JOIN staff_users staff ON staff.id = $1::uuid AND staff.status = 'active'
          JOIN round_holes h ON h.round_id = r.id AND h.display_hole_number = $4
          JOIN hole_results hr ON hr.round_id = r.id AND hr.round_hole_id = h.id
          JOIN scorecards c ON c.round_id = r.id AND c.id = hr.scorecard_id
          JOIN (#{@roster}) e ON e.id = c.round_entry_id
          JOIN playing_groups g ON g.round_id = r.id AND g.id = e.playing_group_id
          JOIN round_holes start ON start.round_id = r.id AND start.id = g.starting_round_hole_id
          #{@scope}
            AND r.state IN ('scoring_open', 'scoring_closed')
            AND c.state IN ('in_progress', 'complete')
          ORDER BY e.player_name, start.display_hole_number, g.starting_position, e.id
          """,
          [staff, event, round, hole]
        ).rows

      for [id, revision, name, duplicate_entry_id, first, position, outcome, gross] <- rows do
        %{
          id: id,
          revision: revision,
          player_name: EntryNames.label(name, duplicate_entry_id),
          group: StartingPositionLabel.format(first, position),
          current_outcome: String.to_existing_atom(outcome),
          current_gross_strokes: gross
        }
      end
    else
      _ -> []
    end
  end

  def scores(_, _, _, _), do: []

  defp options(opts) when is_list(opts) do
    if Keyword.keyword?(opts) and Keyword.keys(opts) -- [:limit, :cursor, :blockers_only] == [] and
         length(Keyword.keys(opts)) == length(Enum.uniq(Keyword.keys(opts))) do
      limit = Keyword.get(opts, :limit, 50)

      blockers_only = Keyword.get(opts, :blockers_only, false)

      with true <- is_boolean(blockers_only),
           true <- is_integer(limit) and limit in 1..50,
           {:ok, time, id} <- cursor(Keyword.get(opts, :cursor)) do
        {:ok, limit, time, id, blockers_only}
      else
        _ -> {:error, :invalid_input}
      end
    else
      {:error, :invalid_input}
    end
  end

  defp options(_), do: {:error, :invalid_input}
  defp cursor(nil), do: {:ok, nil, nil}

  defp cursor(%{inserted_at: %NaiveDateTime{} = time, id: id} = cursor)
       when map_size(cursor) == 2 do
    with {:ok, ^time} <-
           NaiveDateTime.new(
             time.year,
             time.month,
             time.day,
             time.hour,
             time.minute,
             time.second,
             time.microsecond
           ),
         {:ok, id} <- Ecto.UUID.cast(id) do
      {:ok, time, uuid(id)}
    else
      _ -> {:error, :invalid_cursor}
    end
  end

  defp cursor(_), do: {:error, :invalid_cursor}

  defp page(rows, limit, count) do
    items = rows |> Enum.take(limit) |> Enum.map(&item/1)
    last = List.last(items)
    next = if length(rows) > limit, do: %{inserted_at: last.inserted_at, id: last.id}
    {:ok, %{items: items, next_cursor: next, blocker_count: count}}
  end

  defp item([
         _count,
         id,
         status,
         reason,
         recorded,
         current,
         verification,
         historical,
         resolution,
         resolved_at,
         staff_id,
         entry_id,
         result_id,
         scorecard_id,
         inserted_at,
         player_name,
         duplicate_entry_id,
         playing_group_id,
         display_hole_number,
         play_order,
         current_outcome,
         current_gross_strokes,
         original_strokes,
         corrected_strokes
       ]) do
    %{
      id: id,
      status: String.to_existing_atom(status),
      reason: reason,
      hole_result_id: result_id,
      scorecard_id: scorecard_id,
      recorded_revision: recorded,
      current_revision: current,
      stale?: recorded != current,
      verification_status:
        if(verification, do: String.to_existing_atom(verification), else: :pending),
      historical_verification_status: if(historical, do: String.to_existing_atom(historical)),
      resolution_reason: resolution,
      resolved_at: resolved_at,
      resolved_by_staff_user_id: staff_id,
      resolved_by_round_entry_id: entry_id,
      inserted_at: inserted_at,
      player_name: EntryNames.label(player_name, duplicate_entry_id),
      playing_group_id: playing_group_id,
      display_hole_number: display_hole_number,
      play_order: play_order,
      current_outcome: String.to_existing_atom(current_outcome),
      original_strokes: original_strokes,
      corrected_strokes: corrected_strokes,
      current_gross_strokes: current_gross_strokes
    }
  end

  defp uuid(id), do: Ecto.UUID.dump!(id)
end
