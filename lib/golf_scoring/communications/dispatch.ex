defmodule GolfScoring.Communications.Dispatch do
  @moduledoc "Serializes message lifecycle and dispatch creation before any channel work."
  import Ecto.Query
  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.{EventAuthorityLock, StaffUser}
  alias GolfScoring.Audit
  alias GolfScoring.Audit.AuditEvent

  alias GolfScoring.Communications.{
    Audience,
    EventMessage,
    MessageDelivery,
    MessageDispatch,
    Workflow
  }

  alias GolfScoring.Competition.Event
  alias GolfScoring.Repo

  def create_event_message(actor, event_id, attrs) do
    staff(actor, event_id, fn _ ->
      params = attrs |> Map.delete("event_id") |> Map.put(:event_id, event_id)
      message = record(EventMessage, params)

      unless trigger_valid?(message) and Audience.valid?(message) and
               Enum.uniq(message.channels) == message.channels,
             do: Repo.rollback(:invalid_definition)

      message
    end)
  end

  def arm_event_message(actor, message),
    do: change(actor, message, :arm, %{})

  def schedule_event_message(actor, message, at),
    do: change(actor, message, :schedule, %{scheduled_at: at})

  def close_event_message(actor, message), do: change(actor, message, :close, %{})
  def cancel_event_message(actor, message), do: change(actor, message, :cancel, %{})

  defp change(actor, message, action, attrs) do
    staff(actor, message.event_id, fn _ ->
      current = lock(message)
      unless allowed?(current, action, attrs), do: Repo.rollback(:invalid_transition)

      attrs = if action == :arm, do: %{armed_at: DateTime.utc_now()}, else: attrs

      current
      |> Ash.update(attrs, action: action, authorize?: false, return_notifications?: true)
      |> unwrap()
    end)
  end

  defp allowed?(%{state: :draft, trigger: :scheduled_time} = message, :schedule, %{
         scheduled_at: %DateTime{} = at
       }),
       do: DateTime.after?(at, DateTime.utc_now()) and Audience.valid?(message)

  defp allowed?(%{state: :draft, trigger: trigger} = message, :arm, _)
       when trigger != :scheduled_time, do: Audience.valid?(message)

  defp allowed?(%{state: state}, :close, _), do: state in [:armed, :scheduled]
  defp allowed?(%{state: state}, :cancel, _), do: state in [:draft, :armed, :scheduled]
  defp allowed?(_, _, _), do: false

  defp trigger_valid?(%{trigger: t, milestone: nil, round_hole_id: nil} = message)
       when t in [:manual, :scheduled_time],
       do: message.audience != :playing_group or not is_nil(message.audience_id)

  defp trigger_valid?(%{round_id: nil}), do: false

  defp trigger_valid?(%{trigger: t, round_hole_id: id, milestone: nil})
       when t in [:hole_completed, :next_hole_ready], do: not is_nil(id)

  defp trigger_valid?(%{trigger: :holes_completed, round_hole_id: nil, milestone: n}),
    do: n in 1..18

  defp trigger_valid?(%{trigger: :holes_remaining, round_hole_id: nil, milestone: n}),
    do: n in 0..17

  defp trigger_valid?(%{trigger: t, round_hole_id: nil, milestone: nil}),
    do: t in [:round_started, :round_completed]

  defp trigger_valid?(_), do: false

  def trigger_manual_dispatch(actor, message, key) do
    staff(actor, message.event_id, fn actor_id ->
      current = lock(message)

      with %{state: :armed, trigger: :manual} <- current, {:ok, id} <- Ecto.UUID.cast(key) do
        persist(current, "manual:#{id}", nil, actor_id)
      else
        _ -> Repo.rollback(:invalid_manual_dispatch)
      end
    end)
  end

  def trigger_scheduled_dispatch(id) do
    Repo.transaction(fn ->
      event =
        Repo.one(
          from e in Event,
            where:
              e.id in subquery(from m in EventMessage, where: m.id == ^id, select: m.event_id),
            lock: "FOR UPDATE"
        )

      case event do
        nil ->
          Repo.rollback(:not_scheduled)

        %{state: state} when state in [:archived, :cancelled] ->
          Repo.rollback(:inactive_event)

        _ ->
          Repo.one(from m in EventMessage, where: m.id == ^id, lock: "FOR UPDATE") |> scheduled()
      end
    end)
    |> case do
      {:ok, :empty_audience} -> {:error, :empty_audience}
      result -> result
    end
  end

  defp scheduled(%{state: :scheduled, scheduled_at: at} = message) do
    if DateTime.after?(at, DateTime.utc_now()), do: Repo.rollback(:not_due)
    persist(message, "scheduled_time:#{DateTime.to_iso8601(at)}", nil, nil)
  end

  defp scheduled(_), do: Repo.rollback(:not_scheduled)

  defp staff(%StaffUser{id: id}, event, fun) do
    with {:ok, event} <- Ecto.UUID.cast(event), {:ok, id} <- Ecto.UUID.cast(id) do
      Repo.transaction(fn ->
        authorize!(id, event)
        fun.(id)
      end)
    else
      _ -> {:error, :forbidden}
    end
  end

  defp staff(_, _, _), do: {:error, :forbidden}

  defp authorize!(id, event) do
    with {:ok, scope} <- EventAuthorityLock.lock_scope!(event, [id]),
         true <- scope.event.state in ["draft", "published", "live"],
         true <- ActiveEventRole.authorized?(id, event, [:event_admin, :competition_manager]) do
      :ok
    else
      _ -> Repo.rollback(:forbidden)
    end
  end

  defp lock(message) do
    Repo.one(
      from m in EventMessage,
        where: m.id == ^message.id and m.event_id == ^message.event_id,
        lock: "FOR UPDATE"
    ) || Repo.rollback(:invalid_scope)
  end

  def trigger_workflow_dispatch(source) do
    with {:ok, round, time, evidence} <- Workflow.source(source) do
      Repo.transaction(fn -> project(round, time, evidence) end)
    end
  end

  @doc false
  def record_in_transaction(source) do
    true = Repo.in_transaction?()
    Repo.query!("SAVEPOINT message_intents")

    try do
      {:ok, round, time, evidence} = Workflow.source(source)
      project(round, time, evidence)
      :ok
    rescue
      error ->
        Repo.query!("ROLLBACK TO SAVEPOINT message_intents")
        {:error, error.__struct__}
    after
      Repo.query!("RELEASE SAVEPOINT message_intents")
    end
  end

  defp project(round, time, evidence) do
    messages =
      Repo.all(
        from m in EventMessage,
          where: m.round_id == ^round and m.state == :armed and m.armed_at <= ^time,
          where:
            m.event_id in subquery(
              from e in Event, where: e.state not in [:archived, :cancelled], select: e.id
            ),
          order_by: m.id,
          # Serialize projections without blocking foreign-key checks from delivery.
          lock: "FOR NO KEY UPDATE"
      )

    dispatch_matches(messages, evidence, round)
  end

  defp dispatch_matches([], _, _), do: []

  defp dispatch_matches(messages, evidence, round) do
    occurrences = Workflow.occurrences(evidence, round)

    for message <- messages,
        {trigger, group, value} = occurrence <- occurrences,
        Workflow.matches?(message, occurrence),
        dispatch = persist(message, "#{trigger}:#{group}:#{value}", group, nil),
        do: dispatch
  end

  defp persist(message, identity, group, actor_id) do
    case Repo.get_by(MessageDispatch, event_message_id: message.id, trigger_identity: identity) do
      nil -> create_dispatch(message, identity, group, actor_id)
      existing -> existing
    end
  end

  defp create_dispatch(message, identity, group, actor_id) do
    recipients = Audience.resolve(message, group)

    case recipients do
      [] when not is_nil(group) -> nil
      [] when message.trigger == :scheduled_time -> record_empty_audience(message)
      [] -> Repo.rollback(:empty_audience)
      recipients -> insert_dispatch(message, identity, recipients, actor_id)
    end
  end

  # The schedule lock serializes attempts. Keep the first blocked attempt without
  # consuming the trigger identity or writing an audit row on every sweep.
  defp record_empty_audience(message) do
    unless Repo.exists?(
             from a in AuditEvent,
               where:
                 a.target_type == "EventMessage" and a.target_id == ^message.id and
                   a.action == "scheduled_audience_empty"
           ) do
      Audit.record_system_event(
        %{
          action: "scheduled_audience_empty",
          target_type: "EventMessage",
          target_id: message.id,
          context: %{event_id: message.event_id}
        },
        authorize?: false,
        return_notifications?: true
      )
      |> unwrap()
    end

    :empty_audience
  end

  defp insert_dispatch(message, identity, recipients, actor_id) do
    # Ash create actions roll back the outer transaction on a database error.
    # Keep these local writes inside the caller's savepoint instead.
    {1, [dispatch]} =
      Repo.insert_all(
        MessageDispatch,
        [%{event_message_id: message.id, trigger_identity: identity}],
        returning: true
      )

    deliveries =
      for recipient <- recipients, channel <- message.channels do
        %{message_dispatch_id: dispatch.id, recipient_identity: recipient, channel: channel}
      end

    Repo.insert_all(MessageDelivery, deliveries)

    if actor_id do
      Audit.record_staff_event(
        %{
          actor_staff_user_id: actor_id,
          action: "trigger_manual_dispatch",
          target_type: "MessageDispatch",
          target_id: dispatch.id,
          context: %{event_id: message.event_id, event_message_id: message.id}
        },
        authorize?: false,
        return_notifications?: true
      )
      |> unwrap()
    end

    dispatch
  end

  defp record(resource, attrs) do
    resource
    |> Ash.create(attrs, action: :record, authorize?: false, return_notifications?: true)
    |> unwrap()
  end

  defp unwrap({:ok, record, _}), do: record
  defp unwrap({:error, error}), do: Repo.rollback(error)
end
