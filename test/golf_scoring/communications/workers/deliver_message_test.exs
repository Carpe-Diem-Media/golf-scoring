defmodule GolfScoring.Communications.Workers.DeliverMessageTest do
  use ExUnit.Case, async: false
  import GolfScoring.Communications.DeliveryFixtures
  alias GolfScoring.Communications
  alias GolfScoring.Communications.{MessageDelivery, MessageDispatch}
  alias GolfScoring.Communications.Workers.DeliverMessage
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.HoleSubmission
  alias GolfScoringWeb.StandingsFixtures
  @adapters %{email: __MODULE__}
  setup :setup_delivery

  def deliver(request) do
    send(self(), {:called, request, Repo.in_transaction?()})
    Process.get(:outcome, :delivered)
  end

  test "provider work runs only after commit and duplicate attempts are harmless", %{
    delivery: d,
    dispatch: p
  } do
    assert {:ok, {:error, :in_transaction}} =
             Repo.transaction(fn -> DeliverMessage.run(d.id, @adapters) end)

    refute_received {:called, _, _}
    assert {:ok, :delivered} = DeliverMessage.run(d.id, @adapters)
    assert_received {:called, request, false}
    assert request.idempotency_key == d.id
    assert request.recipient_identity == d.recipient_identity
    assert request.body == "Meet at the clubhouse"
    assert {:error, :not_due} = DeliverMessage.run(d.id, @adapters)
    refute_received {:called, _, _}
    assert Repo.get!(MessageDispatch, p.id).state == :completed
  end

  test "timeout backs off durably and a permanent failure stops retries", %{
    delivery: d,
    dispatch: p
  } do
    Process.put(:outcome, {:error, :timeout})
    assert {:ok, :pending} = DeliverMessage.run(d.id, @adapters)
    first = Repo.get!(MessageDelivery, d.id)
    assert first.attempt_count == 1
    assert DateTime.after?(first.next_attempt_at, DateTime.utc_now())
    assert {:error, :not_due} = DeliverMessage.run(d.id, @adapters)
    make_due(d)
    Process.put(:outcome, {:error, :permanent})
    assert {:ok, :failed} = DeliverMessage.run(d.id, @adapters)
    assert Repo.get!(MessageDispatch, p.id).state == :failed
    assert {:error, :not_due} = DeliverMessage.run(d.id, @adapters)
  end

  test "a failed external notice cannot roll back a submitted hole or its in-app delivery", %{
    f: f
  } do
    {:ok, draft} =
      Communications.create_event_message(f.admin, f.event.id, %{
        trigger: :holes_completed,
        milestone: 1,
        round_id: f.round.id,
        audience: :specific_player,
        audience_id: hd(f.entries).player_id,
        body: "Turn",
        channels: [:email, :in_app]
      })

    cleanup_after_test(draft)
    {:ok, _} = Communications.arm_event_message(f.admin, draft)
    {:ok, receipt} = StandingsFixtures.submit(f, f.group, f.entries, f.start_hole, 0)
    dispatch = Repo.get_by!(MessageDispatch, event_message_id: draft.id)
    delivery = Repo.get_by!(MessageDelivery, message_dispatch_id: dispatch.id, channel: :email)
    assert delivery.attempt_count == 0
    assert {:ok, %{state: :partially_completed}} = Communications.deliver_in_app(dispatch.id)
    Process.put(:outcome, {:error, :permanent})
    assert {:ok, :failed} = DeliverMessage.run(delivery.id, @adapters)
    assert_received {:called, _, false}
    assert Repo.get!(HoleSubmission, receipt.id).id == receipt.id
    assert Repo.get!(MessageDispatch, dispatch.id).state == :partially_completed

    assert Repo.get_by!(MessageDelivery, message_dispatch_id: dispatch.id, channel: :in_app).state ==
             :delivered
  end

  test "cancelled definitions cannot send", %{f: f, message: m, delivery: d} do
    {:ok, _} = Communications.cancel_event_message(f.admin, m)
    assert {:error, :not_due} = DeliverMessage.run(d.id, @adapters)
    refute_received {:called, _, _}
  end
end
