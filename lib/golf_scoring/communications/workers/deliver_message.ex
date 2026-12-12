defmodule GolfScoring.Communications.Workers.DeliverMessage do
  @moduledoc "Claims one committed external intent, calls its adapter outside locks, then records the result."
  import Ecto.Query

  alias GolfScoring.Communications.{
    DeliveryAdapter,
    EventMessage,
    MessageDelivery,
    MessageDispatch
  }

  alias GolfScoring.Competition.Event
  alias GolfScoring.Repo

  @lease_seconds 60

  def run(id, adapters) do
    with {:ok, {delivery, operation, request}} <- claim_committed(id, adapters) do
      result = DeliveryAdapter.call(Map.fetch!(adapters, delivery.channel), operation, request)
      Repo.transaction(fn -> finish(delivery, result) end)
    end
  end

  defp claim_committed(id, adapters) do
    if Repo.in_transaction?(),
      do: {:error, :in_transaction},
      else: Repo.transaction(fn -> claim(id, adapters) end)
  end

  def due(adapters) do
    channels = Map.keys(adapters) -- [:in_app]

    from d in MessageDelivery,
      join: p in MessageDispatch,
      on: p.id == d.message_dispatch_id,
      join: m in EventMessage,
      on: m.id == p.event_message_id,
      join: e in Event,
      on: e.id == m.event_id,
      where: d.channel in ^channels and d.state in [:pending, :sent],
      where: is_nil(d.next_attempt_at) or d.next_attempt_at <= ^DateTime.utc_now(),
      where: p.state in [:pending, :dispatching, :partially_completed],
      where:
        d.state == :sent or d.attempt_count > 0 or
          (m.state != :cancelled and e.state not in [:cancelled, :archived])
  end

  defp claim(id, adapters) do
    {delivery, dispatch, event_id, body, stopped} =
      Repo.one(
        from [d, p, m, e] in due(adapters),
          where: d.id == ^id,
          select:
            {d, p, e.id, m.body, m.state == :cancelled or e.state in [:cancelled, :archived]},
          lock:
            fragment(
              "FOR SHARE OF ? SKIP LOCKED FOR KEY SHARE OF ? SKIP LOCKED FOR UPDATE OF ?, ? SKIP LOCKED",
              e,
              m,
              p,
              d
            )
      ) ||
        Repo.rollback(:not_due)

    if dispatch.state == :pending, do: save(dispatch, %{state: :dispatching})

    # The lease expires after an interrupted attempt. The attempt number fences late results.
    claimed =
      save(delivery, %{
        attempt_count: delivery.attempt_count + 1,
        next_attempt_at: DateTime.add(DateTime.utc_now(), @lease_seconds)
      })

    # A lost response can leave an accepted send pending. Never resend after cancellation.
    operation = if stopped or delivery.state == :sent, do: :reconcile, else: :deliver

    {claimed, operation,
     %{
       idempotency_key: claimed.id,
       event_id: event_id,
       channel: claimed.channel,
       recipient_identity: claimed.recipient_identity,
       body: body
     }}
  end

  defp finish(claimed, result) do
    dispatch =
      Repo.one!(
        from p in MessageDispatch, where: p.id == ^claimed.message_dispatch_id, lock: "FOR UPDATE"
      )

    current = Repo.get!(MessageDelivery, claimed.id)
    if current.attempt_count != claimed.attempt_count, do: Repo.rollback(:superseded)

    state = if result == :retry, do: current.state, else: result

    next =
      if state in [:pending, :sent] do
        seconds = min(30 * Integer.pow(2, min(current.attempt_count - 1, 7)), 3600)
        DateTime.add(DateTime.utc_now(), seconds)
      end

    save(current, %{state: state, next_attempt_at: next})

    states =
      Repo.all(
        from d in MessageDelivery,
          where: d.message_dispatch_id == ^dispatch.id,
          select: d.state,
          distinct: true
      )

    save(dispatch, %{state: dispatch_state(states)})
    state
  end

  defp dispatch_state([:delivered]), do: :completed
  defp dispatch_state([:failed]), do: :failed

  defp dispatch_state(states) do
    if :delivered in states or :failed in states, do: :partially_completed, else: :dispatching
  end

  defp save(row, attrs) do
    row
    |> Ecto.Changeset.change(Map.put(attrs, :updated_at, DateTime.utc_now()))
    |> Repo.update!()
  end
end
