defmodule GolfScoring.Communications.Workers.ReconcileDeliveries do
  @moduledoc "Projects due schedules and reconciles committed deliveries independently of scoring."
  use GenServer
  import Ecto.Query
  alias GolfScoring.Communications
  alias GolfScoring.Communications.{EventMessage, MessageDelivery, MessageDispatch}
  alias GolfScoring.Communications.Workers.DeliverMessage
  alias GolfScoring.Competition.Event
  alias GolfScoring.Repo

  def start_link(:disabled), do: :ignore
  def start_link(adapters), do: GenServer.start_link(__MODULE__, adapters)

  @impl true
  def init(adapters) do
    Process.send_after(self(), :sweep, 15_000)
    {:ok, adapters}
  end

  @impl true
  def handle_info(:sweep, adapters) do
    dispatch_due()
    deliver_local()
    if map_size(adapters) > 0, do: run(adapters)
    Process.send_after(self(), :sweep, 15_000)
    {:noreply, adapters}
  end

  def dispatch_due do
    Repo.all(
      from m in EventMessage,
        join: e in Event,
        on: e.id == m.event_id,
        left_join: d in MessageDispatch,
        on: d.event_message_id == m.id,
        where: m.state == :scheduled and m.scheduled_at <= ^DateTime.utc_now() and is_nil(d.id),
        where: e.state not in [:cancelled, :archived],
        select: m.id
    )
    |> Enum.map(&Communications.trigger_scheduled_dispatch/1)
  end

  def deliver_local do
    Repo.all(
      from l in MessageDelivery,
        join: d in MessageDispatch,
        on: d.id == l.message_dispatch_id,
        join: m in EventMessage,
        on: m.id == d.event_message_id,
        join: e in Event,
        on: e.id == m.event_id,
        where: l.channel == :in_app and l.state in [:pending, :sent],
        where: m.state != :cancelled and e.state not in [:cancelled, :archived],
        distinct: true,
        select: d.id
    )
    |> Enum.map(&Communications.deliver_in_app/1)
  end

  def run(adapters, dispatch_id \\ nil) do
    query = DeliverMessage.due(adapters)

    query =
      if dispatch_id, do: where(query, [d], d.message_dispatch_id == ^dispatch_id), else: query

    Repo.all(
      from d in query,
        order_by: [asc: fragment("COALESCE(?, ?)", d.next_attempt_at, d.inserted_at), asc: d.id],
        limit: 50,
        select: d.id
    )
    |> Enum.map(&DeliverMessage.run(&1, adapters))
  end
end
