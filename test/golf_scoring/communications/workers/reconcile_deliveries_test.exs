defmodule GolfScoring.Communications.Workers.ReconcileDeliveriesTest do
  use ExUnit.Case, async: false
  @behaviour GolfScoring.Communications.DeliveryAdapter
  import GolfScoring.Communications.DeliveryFixtures
  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Communications.{MessageDelivery, MessageDispatch}
  alias GolfScoring.Communications.Workers.{DeliverMessage, ReconcileDeliveries}
  alias GolfScoring.Repo
  @adapters %{email: __MODULE__}

  @impl true
  def deliver(request) do
    owner = Process.get(:owner, self())
    send(owner, {:sending, request.idempotency_key})

    if owner != self() do
      receive do
        :finish -> {:error, :permanent}
      end
    else
      Process.get(:send_result, :sent)
    end
  end

  @impl true
  def reconcile(request) do
    send(self(), {:checking, request.idempotency_key})
    :delivered
  end

  setup :setup_delivery

  test "unconfigured channels are skipped and sent messages are checked without resending", %{
    dispatch: p,
    delivery: d
  } do
    assert [] = ReconcileDeliveries.run(%{}, p.id)
    assert [{:ok, :sent}] = ReconcileDeliveries.run(@adapters, p.id)
    assert_received {:sending, key}
    assert key == d.id
    assert [] = ReconcileDeliveries.run(@adapters, p.id)
    make_due(d)
    assert [{:ok, :delivered}] = ReconcileDeliveries.run(@adapters, p.id)
    assert_received {:checking, ^key}
    refute_received {:sending, _}
    assert [] = ReconcileDeliveries.run(@adapters, p.id)
    assert Repo.get!(MessageDispatch, p.id).state == :completed
  end

  for {outcome, state} <- [{:sent, :sent}, {{:error, :timeout}, :pending}] do
    test "cancellation after #{inspect(outcome)} permits only status checks", %{
      f: f,
      message: message,
      delivery: d,
      dispatch: p
    } do
      Process.put(:send_result, unquote(Macro.escape(outcome)))
      assert {:ok, unquote(state)} = DeliverMessage.run(d.id, @adapters)
      assert_received {:sending, key}
      assert {:ok, _} = GolfScoring.Communications.cancel_event_message(f.admin, message)
      make_due(d)
      assert [{:ok, :delivered}] = ReconcileDeliveries.run(@adapters, p.id)
      assert_received {:checking, ^key}
      refute_received {:sending, _}
      assert Repo.get!(MessageDispatch, p.id).state == :completed
    end
  end

  test "a stalled worker loses its lease and cannot overwrite a newer result", %{
    delivery: d,
    dispatch: p
  } do
    parent = self()

    task =
      Task.async(fn ->
        Process.put(:owner, parent)
        Sandbox.unboxed_run(Repo, fn -> DeliverMessage.run(d.id, @adapters) end)
      end)

    assert_receive {:sending, key}, 5000
    assert key == d.id
    assert {:error, :not_due} = DeliverMessage.run(d.id, @adapters)
    make_due(d)
    assert [{:ok, :sent}] = ReconcileDeliveries.run(@adapters, p.id)
    assert_received {:sending, ^key}
    send(task.pid, :finish)
    assert {:error, :superseded} = Task.await(task)
    assert %{state: :sent, attempt_count: 2} = Repo.get!(MessageDelivery, d.id)
  end
end
