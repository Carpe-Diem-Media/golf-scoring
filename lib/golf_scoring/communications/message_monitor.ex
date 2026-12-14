defmodule GolfScoring.Communications.MessageMonitor do
  @moduledoc "Event-scoped authoring choices and delivery counts without recipient contact data."
  import Ecto.Query
  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.StaffUser
  alias GolfScoring.Audit.AuditEvent
  alias GolfScoring.Communications.{EventMessage, MessageDelivery, MessageDispatch}

  alias GolfScoring.Competition.{
    CompetitionSideMembership,
    EntryNames,
    Event,
    Player,
    Round,
    RoundEntry,
    RoundHole
  }

  alias GolfScoring.Repo

  def load(%StaffUser{id: staff}, event, selected) do
    with {:ok, event} <- Ecto.UUID.cast(event),
         true <- ActiveEventRole.authorized?(staff, event, [:event_admin, :competition_manager]) do
      rounds =
        Repo.all(
          from r in Round,
            where: r.event_id == ^event,
            order_by: [r.inserted_at, r.id],
            select: r.id
        )

      round = selected || List.first(rounds)

      if is_nil(round) or round in rounds do
        messages =
          Repo.all(
            from m in EventMessage,
              where: m.event_id == ^event,
              order_by: [desc: m.inserted_at, desc: m.id]
          )

        numbers =
          Repo.all(
            from h in RoundHole,
              where: h.round_id in ^rounds,
              select: {h.id, h.display_hole_number}
          )
          |> Map.new()

        %{
          numbers: numbers,
          rounds: rounds,
          round_numbers: Map.new(Enum.with_index(rounds, 1)),
          round: round,
          messages: messages,
          history: history(event),
          blocked: blocked_schedules(event),
          notices: notices(event, staff),
          targets: targets(round),
          holes: holes(round)
        }
      end
    else
      _ -> nil
    end
  end

  defp blocked_schedules(event) do
    Repo.all(
      from a in AuditEvent,
        join: m in EventMessage,
        on: a.target_id == m.id,
        join: e in Event,
        on: e.id == m.event_id,
        where:
          m.event_id == ^event and m.state == :scheduled and
            e.state not in [:archived, :cancelled],
        where: a.target_type == "EventMessage" and a.action == "scheduled_audience_empty",
        select: {m.id, a.occurred_at}
    )
    |> Map.new()
  end

  defp notices(event, staff) do
    Repo.all(
      from l in MessageDelivery,
        join: d in MessageDispatch,
        on: d.id == l.message_dispatch_id,
        join: m in EventMessage,
        on: m.id == d.event_message_id,
        where: m.event_id == ^event and l.recipient_identity == ^("staff:" <> staff),
        where: l.channel == :in_app and l.state == :delivered,
        order_by: [desc: d.inserted_at],
        select: {d.inserted_at, m.body}
    )
  end

  defp history(event) do
    dispatches =
      Repo.all(
        from d in MessageDispatch,
          join: m in EventMessage,
          on: m.id == d.event_message_id,
          where: m.event_id == ^event,
          order_by: [desc: d.inserted_at, desc: d.id]
      )

    totals =
      Repo.all(
        from l in MessageDelivery,
          join: d in MessageDispatch,
          on: d.id == l.message_dispatch_id,
          join: m in EventMessage,
          on: m.id == d.event_message_id,
          where: m.event_id == ^event,
          group_by: [d.id, l.channel, l.state, l.attempt_count, l.next_attempt_at],
          order_by: [l.channel, l.state, l.next_attempt_at],
          select: %{
            dispatch: d.id,
            channel: l.channel,
            state: l.state,
            attempts: l.attempt_count,
            next: l.next_attempt_at,
            count: count(l.id)
          }
      )
      |> Enum.group_by(& &1.dispatch)

    Enum.group_by(
      dispatches,
      & &1.event_message_id,
      &%{dispatch: &1, deliveries: Map.get(totals, &1.id, [])}
    )
  end

  defp holes(nil), do: []

  defp holes(round) do
    Repo.all(
      from h in RoundHole,
        where: h.round_id == ^round,
        order_by: h.play_order,
        select: {h.display_hole_number, h.id}
    )
  end

  defp targets(nil), do: []

  defp targets(round) do
    rows =
      Repo.all(
        from e in RoundEntry,
          join: p in Player,
          on: p.id == e.player_id,
          left_join: s in CompetitionSideMembership,
          on: s.round_entry_id == e.id,
          where: e.round_id == ^round and e.registration_status in [:expected, :checked_in],
          order_by: [p.surname, p.first_name],
          select: %{
            id: e.id,
            specific_player: p.id,
            playing_group: e.playing_group_id,
            side: s.competition_side_id,
            name: fragment("? || ' ' || ?", p.first_name, p.surname)
          }
      )

    rows = EntryNames.distinguish(rows)

    for type <- [:specific_player, :playing_group, :side],
        {id, names} <- Enum.group_by(rows, &Map.fetch!(&1, type), & &1.name),
        id != nil do
      {type, id, Enum.join(names, ", ")}
    end
    |> Enum.sort_by(&elem(&1, 2))
  end
end
