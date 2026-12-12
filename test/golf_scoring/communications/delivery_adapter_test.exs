defmodule GolfScoring.Communications.DeliveryAdapterTest do
  use ExUnit.Case, async: true
  alias GolfScoring.Communications.DeliveryAdapter

  test "an uncertain result retries with the original delivery identity" do
    request = %{
      idempotency_key: Ecto.UUID.generate(),
      channel: :email,
      recipient_identity: "player:abc",
      event_id: Ecto.UUID.generate(),
      body: "Notice"
    }

    assert :retry = DeliveryAdapter.call(__MODULE__, :deliver, request)
    assert_received {:deliver, ^request}
    assert :delivered = DeliveryAdapter.call(__MODULE__, :reconcile, request)
    assert_received {:reconcile, ^request}
  end

  def deliver(request) do
    send(self(), {:deliver, request})
    exit(:timeout)
  end

  def reconcile(request) do
    send(self(), {:reconcile, request})
    :delivered
  end
end
