defmodule GolfScoring.Communications.DeliveryAdapter do
  @moduledoc """
  Contract for external channels. Adapters must enforce the delivery UUID as
  an idempotency key even after a timeout or a crash before local confirmation.
  A repeated deliver call must recover the original send. Reconcile checks
  status by that same key without sending again, including when the first
  response was lost. Return a permanent error for confirmed non-delivery
  and a transient error while the outcome is unknown. Use bounded timeouts.
  """
  @type request :: %{
          idempotency_key: Ecto.UUID.t(),
          event_id: Ecto.UUID.t(),
          recipient_identity: String.t(),
          channel: :email | :whatsapp,
          body: String.t()
        }
  @type result :: :sent | :delivered | {:error, :timeout | :transient | :permanent}
  @callback deliver(request()) :: result()
  @callback reconcile(request()) :: result()

  def call(adapter, operation, request) when operation in [:deliver, :reconcile] do
    case apply(adapter, operation, [request]) do
      state when state in [:sent, :delivered] -> state
      {:error, :permanent} -> :failed
      _ -> :retry
    end
  rescue
    _ -> :retry
  catch
    :exit, _ -> :retry
  end
end
