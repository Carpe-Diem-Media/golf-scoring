defmodule GolfScoringWeb.Leaderboard.LeaderboardCacheTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures

  test "only an authorized read issues a snapshot and revocation removes it without a score update",
       %{conn: conn} do
    %{fixture: f} = setup_fixture(:both)
    path = "/admin/events/#{f.event.id}/rounds/#{f.round.id}/leaderboard"
    conn = authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#mystery-pending")
    assert has_element?(view, "[phx-hook=LeaderboardCache][data-snapshot-at]")
    role!(f, "competition_manager", "revoked")

    Phoenix.PubSub.broadcast(
      GolfScoring.PubSub,
      "staff_access:#{f.admin.id}",
      :staff_access_changed
    )

    refute has_element?(view, "[data-snapshot-at]")
    refute has_element?(view, "table")
    assert has_element?(view, "#round-leaderboard", "Standings are unavailable.")
  end

  @tag :browser_integration
  test "the authorized tab handles offline and expired standings", %{conn: conn} do
    %{fixture: f} = setup_fixture(:both)
    conn = authenticate(conn, f.admin.email)
    cookie = get_resp_cookies(conn) |> Map.fetch!("_golf_scoring_key") |> Map.fetch!(:value)

    server =
      start_supervised!(
        {Bandit,
         plug: GolfScoringWeb.Endpoint,
         scheme: :http,
         ip: {127, 0, 0, 1},
         port: 0,
         startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    fixture = %{
      url: "http://localhost:#{port}/admin/events/#{f.event.id}/rounds/#{f.round.id}/leaderboard",
      cookie: cookie,
      rule_id: f.rule.id
    }

    {output, status} =
      System.cmd("npm", ["run", "test:browser:phoenix", "--", "leaderboard_cache.spec.js"],
        env: [{"GLS82_BROWSER_FIXTURE", Jason.encode!(fixture)}],
        stderr_to_stdout: true
      )

    assert status == 0, output
    assert output =~ "1 passed", output
  end
end
