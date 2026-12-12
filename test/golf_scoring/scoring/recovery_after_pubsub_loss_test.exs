defmodule GolfScoring.Scoring.RecoveryAfterPubSubLossTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures
  alias GolfScoring.Scoring

  test "manual refresh recovers a missed final submission and reveal from PostgreSQL", %{
    conn: conn
  } do
    %{fixture: f} = setup_fixture(:both)
    submit(f, f.group, f.entries, f.start_hole, 0)
    path = "/admin/events/#{f.event.id}/rounds/#{f.round.id}/leaderboard"
    {:ok, view, _} = live(authenticate(conn, f.admin.email), path)
    assert has_element?(view, "#mystery-pending")

    # Unsubscribe in the LiveView process so only this observer misses the broadcasts.
    :sys.replace_state(view.pid, fn state ->
      :ok = Phoenix.PubSub.unsubscribe(GolfScoring.PubSub, "round:#{f.round.id}")
      state
    end)

    submit(f, f.group_b, f.entries_b, f.start_hole, 0)
    assert has_element?(view, "#mystery-pending")
    {:ok, board} = Scoring.load_leaderboard_for_staff(f.admin, f.event.id, f.round.id)
    assert is_nil(board.pending_message)
    assert Enum.map(board.mystery, & &1.holes_completed) == [1, 1]

    render_click(element(view, "#refresh-standings"))
    refute has_element?(view, "#mystery-pending")
    assert :sys.get_state(view.pid).socket.assigns.board == board
  end
end
