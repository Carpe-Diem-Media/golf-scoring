defmodule GolfScoringWeb.Player.MessageComponentsTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.{Accounts, Communications, Repo}
  alias GolfScoring.Communications.MessageDelivery
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures
  alias GolfScoringWeb.Player.{MessageComponents, Session}

  setup %{conn: conn} do
    owner = Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    f = PaperRecoveryFixtures.setup_submit_fixture!(2)
    [player, other] = f.entries
    {:ok, %{grant: grant}} = Accounts.issue_player_access(f.admin, f.event.id, player.player_id)
    conn = conn |> init_test_session(%{}) |> Session.put_grant_id(grant.id)
    %{conn: conn, f: f, player: player, other: other}
  end

  test "only the player's notice appears and acknowledgement leaves scoring alone", %{
    conn: conn,
    f: f,
    player: player,
    other: other
  } do
    dispatch = notice(f, player, "Lunch & drinks", :required)
    foreign = notice(f, other, "Private update", :optional)
    {:ok, view, html} = live(conn, ~p"/player")
    assert has_element?(view, "#player-messages", "Lunch & drinks")
    assert html =~ "Lunch &amp; drinks"

    for private <- [
          "Private update",
          f.admin.id,
          dispatch.id,
          dispatch.event_message_id,
          foreign.id,
          "player:#{player.player_id}"
        ],
        do: refute(html =~ private)

    delivery = Repo.get_by!(MessageDelivery, message_dispatch_id: dispatch.id)
    assert delivery.read_state == :unseen
    refute has_element?(view, "[phx-click='acknowledge']")
    view |> element("[phx-click='mark_seen']") |> render_click()
    assert Repo.get!(MessageDelivery, delivery.id).read_state == :seen
    view |> element("[phx-click='acknowledge']") |> render_click()
    assert has_element?(view, "#player-messages", "Acknowledged")
    assert Repo.get!(MessageDelivery, delivery.id).read_state == :acknowledged
    assert Repo.get!(f.group.__struct__, f.group.id).scoring_revision == f.group.scoring_revision
  end

  test "another event for the same golfer stays private even with a forged delivery ID", %{
    conn: conn,
    player: player
  } do
    other = PaperRecoveryFixtures.setup_submit_fixture!(2)
    PaperRecoveryFixtures.set_round_state!(other.round, :draft)

    {:ok, entry} =
      GolfScoring.Competition.add_round_entry(other.event.id, other.round.id, player.player_id,
        actor: other.admin
      )

    dispatch = notice(other, entry, "Other event", :required)
    {:ok, _} = Communications.deliver_in_app(dispatch.id)
    delivery = Repo.get_by!(MessageDelivery, message_dispatch_id: dispatch.id)
    {:ok, view, html} = live(conn, ~p"/player")
    refute html =~ "Other event"

    refute render_click(view, "mark_seen", %{"id" => delivery.id, "event_id" => other.event.id}) =~
             "Other event"

    assert has_element?(view, "#player-messages [role=alert]")
    assert Repo.get!(MessageDelivery, delivery.id).read_state == :unseen
  end

  test "refresh shows new notices without requiring an acknowledgement", %{
    conn: conn,
    f: f,
    player: player
  } do
    {:ok, view, _} = live(conn, ~p"/player")
    assert has_element?(view, "#player-messages", "No event messages yet")
    notice(f, player, "Lunch at the clubhouse", :none)
    view |> element("[phx-click='refresh_messages']") |> render_click()
    assert has_element?(view, "#player-messages", "Lunch at the clubhouse")
    view |> element("[phx-click='mark_seen']") |> render_click()
    refute has_element?(view, "[phx-click='acknowledge']")
    assert has_element?(view, "#player-messages", "Read")
  end

  test "revocation clears the inbox and stops an outstanding acknowledgement", %{
    conn: conn,
    f: f,
    player: player
  } do
    dispatch = notice(f, player, "Collect your meal at the halfway house.", :optional)
    {:ok, view, _} = live(conn, ~p"/player")
    view |> element("[phx-click='mark_seen']") |> render_click()
    assert has_element?(view, "#player-messages", "Acknowledgement optional")
    {:ok, _} = Accounts.revoke_player_access(f.admin, f.event.id, player.player_id)
    html = view |> element("[phx-click='acknowledge']") |> render_click()
    refute html =~ "Collect your meal"
    assert html =~ "Messages are unavailable"
    assert Repo.get_by!(MessageDelivery, message_dispatch_id: dispatch.id).read_state == :seen
  end

  test "message bodies are text even if markup reaches the component" do
    message = %{
      id: Ecto.UUID.generate(),
      body: "<b>Lunch</b>",
      read_state: :unseen,
      acknowledgement: :none
    }

    html =
      render_component(&MessageComponents.inbox/1,
        messages: [message],
        error: false
      )

    assert html =~ "&lt;b&gt;Lunch&lt;/b&gt;"
    refute html =~ "<b>Lunch</b>"
  end

  defp notice(f, entry, body, acknowledgement) do
    attrs = %{
      trigger: :manual,
      audience: :specific_player,
      audience_id: entry.player_id,
      body: body,
      channels: [:in_app],
      acknowledgement: acknowledgement
    }

    {:ok, draft} = Communications.create_event_message(f.admin, f.event.id, attrs)
    {:ok, message} = Communications.arm_event_message(f.admin, draft)

    {:ok, dispatch} =
      Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())

    dispatch
  end
end
