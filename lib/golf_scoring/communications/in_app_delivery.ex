defmodule GolfScoring.Communications.InAppDelivery do
  @moduledoc "Delivers committed dispatches and records player presentation separately from transport."
  import Ecto.Query
  alias GolfScoring.Accounts.{PlayerAccessGrant, PlayerAccessGrantGuard}
  alias GolfScoring.Communications.{EventMessage, MessageDelivery, MessageDispatch}
  alias GolfScoring.Competition.{Event, RoundEntry}
  alias GolfScoring.Repo

  def deliver_in_app(id) do
    Repo.transaction(fn ->
      id = uuid!(id)

      event_id =
        Repo.one(
          from p in MessageDispatch,
            join: m in EventMessage,
            on: m.id == p.event_message_id,
            where: p.id == ^id,
            select: m.event_id
        )

      lock_event(event_id || Repo.rollback(:unavailable))
      deliver(id)
    end)
  end

  defp deliver(id) do
    dispatch =
      Repo.one(
        from d in MessageDispatch,
          join: m in EventMessage,
          on: m.id == d.event_message_id,
          where: d.id == ^id and ^:in_app in m.channels and m.state != :cancelled,
          lock: fragment("FOR UPDATE OF ?", d)
      ) || Repo.rollback(:unavailable)

    if dispatch.state in [:pending, :dispatching, :partially_completed] do
      if dispatch.state == :pending, do: set_field(dispatch, :state, :dispatching)
      deliveries = from d in MessageDelivery, where: d.message_dispatch_id == ^id
      local = from d in deliveries, where: d.channel == :in_app
      now = DateTime.utc_now()

      Repo.update_all(from(d in local, where: d.state == :pending),
        set: [state: :sent, updated_at: now]
      )

      Repo.update_all(from(d in local, where: d.state == :sent),
        set: [state: :delivered, read_state: :unseen, updated_at: now]
      )

      incomplete = Repo.exists?(from d in deliveries, where: d.state != :delivered)
      state = if incomplete, do: :partially_completed, else: :completed
      set_field(dispatch, :state, state)
    else
      dispatch
    end
  end

  def player_inbox(grant, event_id) do
    with_player(grant, event_id, fn query ->
      # Catch up on committed intents on the next interaction, even after an offline round.
      Repo.all(
        from [d, p, m] in query,
          where: d.state in [:pending, :sent] and m.state != :cancelled,
          order_by: p.id,
          select: p.id
      )
      |> Enum.each(&deliver/1)

      Repo.all(
        from [d, _p, m] in query,
          where: d.state == :delivered,
          order_by: [desc: d.inserted_at, desc: d.id],
          select: %{
            id: d.id,
            body: m.body,
            read_state: d.read_state,
            acknowledgement: m.acknowledgement
          }
      )
    end)
  end

  def mark_in_app_message_seen(grant, event_id, id), do: transition(grant, event_id, id, :seen)

  def acknowledge_in_app_message(grant, event_id, id),
    do: transition(grant, event_id, id, :acknowledged)

  defp transition(grant, event_id, id, target) do
    with_player(grant, event_id, fn query ->
      id = uuid!(id)

      row =
        Repo.one(
          from [d, _p, m] in query,
            where: d.id == ^id and d.state == :delivered,
            select: {d, m.acknowledgement},
            lock: fragment("FOR UPDATE OF ?", d)
        )

      advance(row, target)
    end)
  end

  defp advance(nil, _), do: Repo.rollback(:forbidden)
  defp advance({_, :none}, :acknowledged), do: Repo.rollback(:acknowledgement_disabled)
  defp advance({%{read_state: :unseen}, _}, :acknowledged), do: Repo.rollback(:not_seen)
  defp advance({%{read_state: :acknowledged}, _}, _), do: :acknowledged
  defp advance({delivery, _}, target), do: set_field(delivery, :read_state, target).read_state

  defp set_field(row, field, value) do
    if Map.fetch!(row, field) == value do
      row
    else
      row
      |> Ecto.Changeset.change([{field, value}, {:updated_at, DateTime.utc_now()}])
      |> Repo.update!()
    end
  end

  defp with_player(%PlayerAccessGrant{id: id}, event_id, fun) do
    Repo.transaction(fn ->
      event_id = uuid!(event_id)
      id = uuid!(id)
      lock_event(event_id)
      PlayerAccessGrantGuard.portal_available?(Repo, event_id) || Repo.rollback(:forbidden)

      grant =
        Repo.one(
          from g in PlayerAccessGrant,
            where: g.id == ^id and g.event_id == ^event_id and g.state == :active,
            lock: "FOR SHARE"
        )

      if is_nil(grant) or PlayerAccessGrantGuard.grant_expired?(grant, DateTime.utc_now()),
        do: Repo.rollback(:forbidden)

      fun.(inbox_query(event_id, grant.player_id))
    end)
  end

  defp with_player(_, _, _), do: {:error, :forbidden}

  # Use the same event-before-grant order as revocation and event-before-message as cancellation.
  defp lock_event(event_id) do
    Repo.one(
      from e in Event,
        where: e.id == ^event_id and e.state not in [:cancelled, :archived],
        select: e.id,
        lock: "FOR SHARE"
    ) || Repo.rollback(:forbidden)
  end

  defp inbox_query(event_id, player_id) do
    recipient = "player:#{player_id}"

    from d in MessageDelivery,
      join: p in MessageDispatch,
      on: p.id == d.message_dispatch_id,
      join: m in EventMessage,
      on: m.id == p.event_message_id,
      as: :message,
      where: m.event_id == ^event_id,
      where: d.channel == :in_app and d.recipient_identity == ^recipient,
      where:
        exists(
          from r in RoundEntry,
            where:
              r.event_id == ^event_id and r.player_id == ^player_id and
                r.registration_status in [:expected, :checked_in],
            where:
              is_nil(parent_as(:message).round_id) or r.round_id == parent_as(:message).round_id or
                (parent_as(:message).audience == :all_event_players and
                   parent_as(:message).trigger in [:manual, :scheduled_time]),
            select: 1
        )
  end

  defp uuid!(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      :error -> Repo.rollback(:forbidden)
    end
  end
end
