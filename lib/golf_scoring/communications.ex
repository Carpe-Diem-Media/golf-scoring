defmodule GolfScoring.Communications do
  @moduledoc "Event messages and durable dispatch intents. Delivery happens separately."
  use Ash.Domain

  resources do
    resource GolfScoring.Communications.EventMessage
    resource GolfScoring.Communications.MessageDispatch
    resource GolfScoring.Communications.MessageDelivery
  end

  require Logger
  alias GolfScoring.Communications.Dispatch
  alias GolfScoring.Communications.InAppDelivery

  defdelegate deliver_in_app(dispatch_id), to: InAppDelivery
  defdelegate player_inbox(grant, event_id), to: InAppDelivery
  defdelegate mark_in_app_message_seen(grant, event_id, id), to: InAppDelivery
  defdelegate acknowledge_in_app_message(grant, event_id, id), to: InAppDelivery

  defdelegate create_event_message(actor, event_id, attrs), to: Dispatch
  defdelegate arm_event_message(actor, message), to: Dispatch
  defdelegate schedule_event_message(actor, message, at), to: Dispatch
  defdelegate cancel_event_message(actor, message), to: Dispatch
  defdelegate close_event_message(actor, message), to: Dispatch
  defdelegate trigger_manual_dispatch(actor, message, key), to: Dispatch
  defdelegate trigger_scheduled_dispatch(message_id), to: Dispatch
  defdelegate trigger_workflow_dispatch(source), to: Dispatch

  @doc "Records local intents with their source, isolating failures so scores can still commit."
  def record_intents({kind, id} = source) do
    case Dispatch.record_in_transaction(source) do
      :ok ->
        :ok

      {:error, type} ->
        Logger.warning("Message dispatch failed for #{kind} #{id} (#{inspect(type)})")
    end
  end
end
