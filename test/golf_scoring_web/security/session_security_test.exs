defmodule GolfScoringWeb.Security.SessionSecurityTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias GolfScoring.Accounts
  alias GolfScoringWeb.Player.Session
  alias GolfScoringWeb.StandingsFixtures, as: Staff

  test "credential responses prevent referrer forwarding and caching", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)

    {:ok, %{token: token}} =
      Accounts.issue_player_access(f.admin, f.event.id, hd(f.entries).player_id)

    for credential <- [token, "invalid"] do
      response = get(conn, "/player/access", %{"token" => credential})
      assert get_resp_header(response, "referrer-policy") == ["no-referrer"]
      assert get_resp_header(response, "cache-control") == ["no-store"]
    end
  end

  test "public and player sessions cannot enter staff operations or issue access", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    [scorer, other] = f.entries
    {:ok, %{token: token}} = Accounts.issue_player_access(f.admin, f.event.id, scorer.player_id)
    player = get(conn, "/player/access", %{"token" => token})
    desk = "/admin/events/#{f.event.id}/rounds/#{f.round.id}/registration"

    for browser <- [conn, player] do
      assert redirected_to(get(browser, desk)) == "/admin/sign-in"
      response = post(browser, desk <> "/access", %{"entry" => other.id, "grant" => ""})
      assert redirected_to(response) == "/admin/sign-in"
    end

    assert redirected_to(get(conn, "/player")) == "/player/access-denied"

    assert redirected_to(get(Staff.authenticate(conn, f.admin.email), "/player")) ==
             "/player/access-denied"
  end

  test "reissue and revocation invalidate mounted and returning players", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    entry = hd(f.entries)
    {:ok, first} = Accounts.issue_player_access(f.admin, f.event.id, entry.player_id)
    original = get(conn, "/player/access", %{"token" => first.token})
    {:ok, old, _} = live(original, "/player")
    assert has_element?(old, "#round-details")
    {:ok, second} = Accounts.reissue_player_access(f.admin, f.event.id, entry.player_id)
    assert_denied(conn, original, old, first.token)
    replacement = get(conn, "/player/access", %{"token" => second.token})
    {:ok, current, _} = live(replacement, "/player")
    assert has_element?(current, "#round-details")
    {:ok, _} = Accounts.revoke_player_access(f.admin, f.event.id, entry.player_id)
    assert_denied(conn, replacement, current, second.token)
  end

  defp assert_denied(conn, browser, view, token) do
    render_click(view, "refresh_messages", %{})
    refute has_element?(view, "#round-details")
    refute has_element?(view, "#player-scorecard-link")
    denied = get(browser, "/player")
    assert redirected_to(denied) == "/player/access-denied"
    assert is_nil(Session.grant_id(denied))
    assert get(conn, "/player/access", %{"token" => token}).status == 401
  end
end
