defmodule GolfScoring.Communications.Workers.ReconcileDeliveries do
  @moduledoc "Resumes due sends and status checks from PostgreSQL when adapters are configured."
  use GenServer
  import Ecto.Query
  alias GolfScoring.Communications.Workers.DeliverMessage
  alias GolfScoring.Repo

  def start_link(adapters) when map_size(adapters) == 0, do: :ignore
  def start_link(adapters), do: GenServer.start_link(__MODULE__, adapters)

  @impl true
  def init(adapters) do
    send(self(), :sweep)
    {:ok, adapters}
  end

  @impl true
  def handle_info(:sweep, adapters) do
    run(adapters)
    Process.send_after(self(), :sweep, 15_000)
    {:noreply, adapters}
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
