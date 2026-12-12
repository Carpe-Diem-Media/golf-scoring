defmodule GolfScoring.Security.AccessTokenLeakageTest do
  use GolfScoringWeb.ConnCase, async: false
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  require Logger
  alias GolfScoring.{Accounts, Repo}
  alias GolfScoring.Accounts.PlayerAccessToken
  alias GolfScoringWeb.StandingsFixtures, as: Staff

  test "exchange and subsequent navigation keep both generations of credentials private", %{
    conn: conn
  } do
    f = Staff.sandbox_fixture!(:standard)
    player = hd(f.entries).player_id
    previous = Logger.get_module_level(Phoenix.Logger)
    Logger.put_module_level(Phoenix.Logger, :debug)

    on_exit(fn ->
      Logger.delete_module_level(Phoenix.Logger)
      for {module, level} <- previous, do: Logger.put_module_level(module, level)
    end)

    {tokens, logs} =
      with_log(fn ->
        {:ok, first} = Accounts.issue_player_access(f.admin, f.event.id, player)
        {:ok, next} = Accounts.reissue_player_access(f.admin, f.event.id, player)
        tokens = [first.token, next.token]
        rejected = get(conn, "/player/access?token=" <> first.token)
        assert rejected.status == 401
        accepted = get(conn, "/player/access?token=" <> next.token)

        private!(
          [
            rejected.resp_body,
            rejected.resp_headers,
            accepted.resp_body,
            accepted.resp_headers,
            get_session(accepted)
          ],
          tokens
        )

        assert redirected_to(accepted) == "/player"
        home = get(accepted, "/player")
        {:ok, view, _} = live(accepted, "/player")
        private!([home.resp_body, home.resp_headers, render(view)], tokens)
        {:ok, _} = Accounts.revoke_player_access(f.admin, f.event.id, player)
        tokens
      end)

    private!(logs, tokens)

    unless String.contains?(logs, "/player/access"),
      do: flunk("expected captured request logging")

    params = [Staff.uuid(player)]

    grants =
      Repo.query!(
        "SELECT token_digest, row_to_json(g)::text FROM player_access_grants g WHERE player_id=$1",
        params
      ).rows

    assert length(grants) == 2

    for token <- tokens do
      assert Enum.any?(grants, fn [digest, _] -> digest == PlayerAccessToken.digest(token) end),
             "missing grant digest"
    end

    audits =
      Repo.query!("SELECT row_to_json(a)::text FROM audit_events a WHERE target_id=$1", params).rows

    assert length(audits) >= 2
    private!([grants, audits], tokens)
  end

  # Never include response bodies, captured logs or credentials in a failure message.
  defp private!(data, tokens) do
    if String.contains?(:erlang.term_to_binary(data), tokens),
      do: flunk("plaintext credential outside the exchange request")
  end
end
