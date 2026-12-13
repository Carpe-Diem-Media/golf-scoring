defmodule GolfScoring.Competition.Services.EventOperations do
  @moduledoc "Manager-only counts and Event Admin course choices for the staff dashboard. No player or rule data leaves this read."
  import Ecto.Query
  alias GolfScoring.Accounts.{EventStaffAssignment, StaffUser}
  alias GolfScoring.Competition.{Event, Round, RoundEntry}
  alias GolfScoring.Competition.Services.OpenRound
  alias GolfScoring.GolfCatalog.Course
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.Services.{FinalizationReadiness, GroupSupport}
  alias GolfScoring.SideCompetitions.Board

  def load(%StaffUser{id: id} = actor, requested) do
    events =
      Repo.all(
        from e in Event,
          join: a in EventStaffAssignment,
          on: a.event_id == e.id,
          join: u in StaffUser,
          on: u.id == a.staff_user_id,
          where:
            u.id == ^id and u.status == :active and a.status == :active and
              a.role in [:event_admin, :competition_manager] and
              e.state != :archived,
          group_by: e.id,
          order_by: [asc: e.state == :cancelled, desc: e.inserted_at, asc: e.id],
          select: %{
            id: e.id,
            state: e.state,
            name: e.name,
            playing_date: e.playing_date,
            created: e.inserted_at,
            admin?: fragment("bool_or(? = 'event_admin')", a.role)
          }
      )

    selected =
      if is_nil(requested), do: List.first(events), else: Enum.find(events, &(&1.id == requested))

    %{
      events: events,
      selected: selected,
      courses: round_courses(selected),
      rounds:
        if(selected && selected.state != :cancelled, do: rounds(actor, selected.id), else: [])
    }
  end

  defp round_courses(%{admin?: true, state: state}) when state in [:draft, :published, :live] do
    Repo.all(
      from c in Course,
        where: c.status == :active,
        order_by: [c.name, c.location, c.id],
        select: {c.name, c.location, c.id}
    )
    |> Enum.map(fn {name, location, id} -> {"#{name} (#{location})", id} end)
  end

  defp round_courses(_), do: nil

  defp rounds(actor, event) do
    Repo.all(
      from r in Round,
        join: c in Course,
        on: c.id == r.course_id,
        where: r.event_id == ^event,
        order_by: [r.inserted_at, r.id],
        select: {r.id, c.name, r.state}
    )
    |> Enum.map(fn
      {id, course, :cancelled} -> %{id: id, course: course, state: :cancelled, counts: nil}
      {id, course, _} -> summary(actor, event, id, course)
    end)
  end

  defp summary(actor, event, id, course) do
    FinalizationReadiness.with_report(actor, event, id, fn round, report ->
      registration =
        Repo.all(
          from e in RoundEntry,
            where: e.round_id == ^id,
            group_by: e.registration_status,
            select: {e.registration_status, count(e.id)}
        )
        |> Map.new()

      blockers =
        if round.state == :finalized,
          do: List.delete(report.blockers, :scoring_not_closed),
          else: report.blockers

      counts = %{
        registration: registration,
        attention:
          Enum.count(GroupSupport.load(actor, event, id, nil), &(&1.state == :attention_required)),
        opening: OpenRound.opening_counts(round),
        missing: Enum.count(blockers, &match?({:missing_hole_result, _, _}, &1)),
        verification: Enum.count(blockers, &match?({:verification_required, _, _}, &1)),
        queries: Enum.count(blockers, &match?({:open_score_query, _}, &1)),
        finalization: length(blockers),
        prizes: Board.prizegiving_counts(round, report),
        standings_unavailable: :standings_not_reproducible in blockers
      }

      %{id: id, course: course, state: round.state, counts: counts}
    end)
    |> case do
      {:error, _} -> %{id: id, course: course, state: :unavailable, counts: nil}
      summary -> summary
    end
  end
end
