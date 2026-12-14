defmodule GolfScoringWeb.PageControllerTest do
  use GolfScoringWeb.ConnCase

  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Repo
  alias GolfScoringWeb.Player.Session

  test "visitors get private link guidance and a guarded staff entry", %{conn: conn} do
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ "Golf Scoring"
    assert html =~ "private link"
    assert html =~ ~s(href="/admin")
    refute html =~ ~s(href="/player")
    refute html =~ "Peace of mind from prototype to production"
    assert redirected_to(get(conn, ~p"/admin")) == ~p"/admin/sign-in"
  end

  test "a stale player session still goes through the grant guard", %{conn: conn} do
    owner = Sandbox.start_owner!(Repo)
    on_exit(fn -> Sandbox.stop_owner(owner) end)

    grant_id = Ecto.UUID.generate()
    conn = init_test_session(conn, %{Session.session_key() => grant_id})
    html = conn |> get(~p"/") |> html_response(200)
    assert html =~ ~s(href="/player")
    refute html =~ grant_id
    assert redirected_to(get(conn, ~p"/player")) == ~p"/player/access-denied"
  end
end
