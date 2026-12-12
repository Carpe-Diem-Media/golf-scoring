defmodule GolfScoring.Communications.DeliveryFixtures do
  @moduledoc false
  import Ecto.Query
  import ExUnit.Callbacks, only: [on_exit: 1]
  alias GolfScoring.Communications
  alias GolfScoring.Communications.{MessageDelivery, MessageDispatch}
  alias GolfScoring.Repo
  alias GolfScoringWeb.StandingsFixtures

  def setup_delivery(_) do
    %{fixture: f} = StandingsFixtures.setup_fixture()

    attrs = %{
      trigger: :manual,
      audience: :specific_player,
      audience_id: hd(f.entries).player_id,
      body: "Meet at the clubhouse",
      channels: [:email]
    }

    {:ok, draft} = Communications.create_event_message(f.admin, f.event.id, attrs)
    cleanup_after_test(draft)
    {:ok, message} = Communications.arm_event_message(f.admin, draft)

    {:ok, dispatch} =
      Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())

    delivery = Repo.get_by!(MessageDelivery, message_dispatch_id: dispatch.id)
    %{f: f, message: message, dispatch: dispatch, delivery: delivery}
  end

  def make_due(delivery) do
    Repo.update_all(from(d in MessageDelivery, where: d.id == ^delivery.id),
      set: [next_attempt_at: DateTime.add(DateTime.utc_now(), -1)]
    )
  end

  def cleanup_after_test(message) do
    on_exit(fn ->
      {:ok, _} =
        Repo.transaction(fn ->
          ids = from(d in MessageDispatch, where: d.event_message_id == ^message.id, select: d.id)

          Repo.delete_all(
            from d in MessageDelivery, where: d.message_dispatch_id in subquery(ids)
          )

          Repo.delete_all(
            from a in GolfScoring.Audit.AuditEvent,
              where: a.target_type == "MessageDispatch" and a.target_id in subquery(ids)
          )

          Repo.delete_all(from d in MessageDispatch, where: d.event_message_id == ^message.id)
          Repo.delete_all(from m in Communications.EventMessage, where: m.id == ^message.id)
        end)
    end)
  end
end
