defmodule GolfScoring.Communications.InAppDeliveryTest do
  use ExUnit.Case, async: false
  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.{Accounts, Communications, Repo}
  alias GolfScoring.Communications.{MessageDelivery, MessageDispatch}
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures

  setup do
    owner = Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    f = PaperRecoveryFixtures.setup_submit_fixture!(2)

    [player, other] =
      Enum.map(f.entries, fn entry ->
        {:ok, %{grant: grant}} =
          Accounts.issue_player_access(f.admin, f.event.id, entry.player_id)

        grant
      end)

    %{f: f, player: player, other: other}
  end

  test "delivery survives offline play and retries without marking the message seen", %{
    f: f,
    player: player
  } do
    dispatch = send_message(f, player)

    assert {:ok, [%{id: id, body: "Lunch", read_state: :unseen}]} =
             Communications.player_inbox(player, f.event.id)

    assert {:ok, %{state: :completed}} = Communications.deliver_in_app(dispatch.id)
    assert %{state: :delivered} = Repo.get!(MessageDelivery, id)

    assert {:ok, [%{id: ^id, read_state: :unseen}]} =
             Communications.player_inbox(player, f.event.id)
  end

  test "acknowledgement requires seeing the notice and never changes scores or access", %{
    f: f,
    player: player
  } do
    dispatch = send_message(f, player, %{acknowledgement: :required, channels: [:in_app, :email]})
    assert {:ok, %{state: :partially_completed}} = Communications.deliver_in_app(dispatch.id)
    email = Repo.get_by!(MessageDelivery, message_dispatch_id: dispatch.id, channel: :email)
    assert email.state == :pending
    assert is_nil(email.read_state)

    assert {:ok, [%{id: id, acknowledgement: :required}]} =
             Communications.player_inbox(player, f.event.id)

    assert {:error, :not_seen} = Communications.acknowledge_in_app_message(player, f.event.id, id)

    assert {:error, :forbidden} =
             Communications.mark_in_app_message_seen(player, f.event.id, email.id)

    assert {:ok, :seen} = Communications.mark_in_app_message_seen(player, f.event.id, id)

    for _ <- 1..2 do
      assert {:ok, :acknowledged} =
               Communications.acknowledge_in_app_message(player, f.event.id, id)
    end

    assert {:ok, :acknowledged} = Communications.mark_in_app_message_seen(player, f.event.id, id)
    assert {:ok, _} = Communications.deliver_in_app(dispatch.id)
    assert {:ok, [%{read_state: :acknowledged}]} = Communications.player_inbox(player, f.event.id)
    assert Repo.get!(MessageDispatch, dispatch.id).state == :partially_completed
    assert Repo.get!(f.group.__struct__, f.group.id).scoring_revision == f.group.scoring_revision
    assert Repo.get!(player.__struct__, player.id).updated_at == player.updated_at
  end

  test "only the intended player with a current event grant can read or acknowledge", %{
    f: f,
    player: player,
    other: other
  } do
    send_message(f, player, %{acknowledgement: :optional})
    assert {:ok, [%{id: id}]} = Communications.player_inbox(player, f.event.id)

    assert {:ok, []} =
             Communications.player_inbox(%{other | player_id: player.player_id}, f.event.id)

    assert {:error, :forbidden} = Communications.player_inbox(player, Ecto.UUID.generate())
    assert {:error, :forbidden} = Communications.player_inbox(f.admin, f.event.id)
    assert {:error, :forbidden} = Communications.mark_in_app_message_seen(other, f.event.id, id)
    assert {:ok, :seen} = Communications.mark_in_app_message_seen(player, f.event.id, id)
    assert {:error, :forbidden} = Communications.acknowledge_in_app_message(other, f.event.id, id)
    assert {:ok, _} = Accounts.revoke_player_access(f.admin, f.event.id, player.player_id)
    assert {:error, :forbidden} = Communications.player_inbox(player, f.event.id)

    assert {:error, :forbidden} =
             Communications.acknowledge_in_app_message(player, f.event.id, id)

    assert Repo.get!(MessageDelivery, id).read_state == :seen
  end

  test "an ordinary notice cannot be acknowledged and lost eligibility hides it", %{
    f: f,
    player: player
  } do
    send_message(f, player)
    assert {:ok, [%{id: id}]} = Communications.player_inbox(player, f.event.id)
    assert {:ok, :seen} = Communications.mark_in_app_message_seen(player, f.event.id, id)

    assert {:error, :acknowledgement_disabled} =
             Communications.acknowledge_in_app_message(player, f.event.id, id)

    Repo.query!("UPDATE round_entries SET registration_status='no_show' WHERE id=$1::uuid", [
      Ecto.UUID.dump!(hd(f.entries).id)
    ])

    assert {:ok, []} = Communications.player_inbox(player, f.event.id)
  end

  test "cancellation before delivery leaves the inbox empty", %{f: f, player: player} do
    dispatch = send_message(f, player)
    message = Repo.get!(Communications.EventMessage, dispatch.event_message_id)
    assert {:ok, _} = Communications.cancel_event_message(f.admin, message)
    assert {:error, :unavailable} = Communications.deliver_in_app(dispatch.id)
    assert {:ok, []} = Communications.player_inbox(player, f.event.id)
  end

  defp send_message(f, player, opts \\ %{}) do
    attrs =
      Map.merge(
        %{
          trigger: :manual,
          audience: :specific_player,
          audience_id: player.player_id,
          body: "Lunch",
          channels: [:in_app]
        },
        opts
      )

    {:ok, draft} = Communications.create_event_message(f.admin, f.event.id, attrs)
    {:ok, message} = Communications.arm_event_message(f.admin, draft)

    {:ok, dispatch} =
      Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())

    dispatch
  end
end
