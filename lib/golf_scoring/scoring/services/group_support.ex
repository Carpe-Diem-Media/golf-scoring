defmodule GolfScoring.Scoring.Services.GroupSupport do
  @moduledoc "Read-only group diagnostics for event staff with handover authority."
  import Ecto.Query
  alias GolfScoring.Accounts.{EventStaffAssignment, StaffUser}

  alias GolfScoring.Competition.{
    EntryNames,
    Event,
    GroupRoleAssignment,
    Player,
    PlayingGroup,
    Round,
    RoundEntry,
    RoundHole,
    StartingPositionLabel
  }

  alias GolfScoring.Competition.Services.HandoverGroupRole
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.{HoleResult, HoleSubmission, Scorecard, ScoreQuery, ScoreVerification}

  def load(%StaffUser{id: actor}, event, round, group) do
    with {:ok, event} <- Ecto.UUID.cast(event),
         {:ok, round} <- Ecto.UUID.cast(round),
         {:ok, id} <- group_id(group) do
      actor |> scoped_groups(event, round) |> select_group(id)
    else
      _ -> nil
    end
  end

  defp scoped_groups(actor, event, round) do
    from g in PlayingGroup,
      join: r in Round,
      on: r.id == g.round_id and r.event_id == ^event,
      join: event_record in Event,
      on: event_record.id == r.event_id,
      left_join: h in RoundHole,
      on: h.id == g.starting_round_hole_id and h.round_id == r.id,
      where:
        g.round_id == ^round and
          exists(
            from a in EventStaffAssignment,
              join: u in StaffUser,
              on: u.id == a.staff_user_id and u.status == :active,
              where:
                a.staff_user_id == ^actor and a.event_id == ^event and a.status == :active and
                  a.role in [:event_admin, :competition_manager, :scoring_support],
              select: 1
          ),
      order_by: [h.play_order, g.starting_position, g.id],
      select: %{
        id: g.id,
        state: g.state,
        round_state: r.state,
        event_state: event_record.state,
        start_id: h.id,
        number: h.display_hole_number,
        position: g.starting_position,
        revision: g.scoring_revision
      }
  end

  defp select_group(groups, nil), do: groups |> Repo.all() |> Enum.map(&label/1)

  defp select_group(groups, id) do
    case Repo.one(from g in groups, where: g.id == ^id) do
      nil -> nil
      row -> details(label(row))
    end
  end

  defp group_id(nil), do: {:ok, nil}
  defp group_id(id), do: Ecto.UUID.cast(id)

  defp label(%{number: number, position: pos} = row) do
    start =
      if number && pos, do: StartingPositionLabel.format(number, pos), else: "Start unassigned"

    Map.put(row, :start, start)
  end

  defp vacancies(%{round_state: :scoring_open, state: :attention_required} = group, members) do
    latest =
      Repo.all(
        from a in GroupRoleAssignment,
          where: a.playing_group_id == ^group.id,
          distinct: a.role,
          order_by: [asc: a.role, desc: a.assignment_version],
          select: %{id: a.id, role: a.role, state: a.state, entry: a.round_entry_id}
      )

    for %{state: :revoked} = assignment <- latest,
        Enum.any?(
          members,
          &(&1.id == assignment.entry and &1.participation_status == :withdrawn)
        ),
        into: %{},
        do: {assignment.role, assignment.id}
  end

  defp vacancies(_, _), do: %{}

  defp details(group) do
    members =
      Repo.all(
        from e in RoundEntry,
          join: p in Player,
          on: p.id == e.player_id,
          left_join: a in GroupRoleAssignment,
          on:
            a.playing_group_id == e.playing_group_id and a.round_entry_id == e.id and
              a.state == :active,
          where: e.playing_group_id == ^group.id,
          order_by: [p.surname, p.first_name, e.id],
          select: %{
            id: e.id,
            name: fragment("? || ' ' || ?", p.first_name, p.surname),
            assignment: a.id,
            role: a.role,
            version: a.assignment_version,
            registration_status: e.registration_status,
            participation_status: e.participation_status
          }
      )
      |> EntryNames.distinguish()

    receipt =
      Repo.one(
        from s in HoleSubmission,
          join: h in RoundHole,
          on: h.id == s.round_hole_id,
          left_join: next in RoundHole,
          on: next.round_id == h.round_id,
          on: next.play_order == fragment("mod(?, 18) + 1", h.play_order),
          where: s.playing_group_id == ^group.id,
          order_by: [desc: s.expected_group_score_revision],
          limit: 1,
          select: %{
            hole: h.display_hole_number,
            next_id: next.id,
            next_number: next.display_hole_number,
            revision: s.expected_group_score_revision + 1
          }
      )

    cards =
      from c in Scorecard,
        join: e in RoundEntry,
        on: e.id == c.round_entry_id,
        where: e.playing_group_id == ^group.id

    queries =
      Repo.one(
        from c in cards,
          join: q in ScoreQuery,
          on: q.scorecard_id == c.id,
          where: q.status in ^ScoreQuery.unresolved_statuses(),
          select: count(q.id)
      )

    pending =
      Repo.one(
        from c in cards,
          join: h in HoleResult,
          on: h.scorecard_id == c.id,
          left_join: v in ScoreVerification,
          on:
            v.hole_result_id == h.id and v.hole_result_revision == h.revision and
              v.status in [:verified, :overridden],
          where: is_nil(v.id),
          select: count(h.id)
      )

    eligible =
      for m <- members,
          is_nil(m.role),
          HandoverGroupRole.eligible_replacement?(group.round_state, m),
          do: m

    Map.merge(group, %{
      options: for(m <- eligible, do: {m.name, m.id}),
      vacancy_options: for(m <- eligible, m.participation_status == :active, do: {m.name, m.id}),
      vacancies: vacancies(group, members),
      members: members,
      receipt: receipt,
      queries: queries,
      pending: pending
    })
  end
end
