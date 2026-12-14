defmodule GolfScoringWeb.PageController do
  use GolfScoringWeb, :controller

  alias GolfScoringWeb.Player.Session

  def home(conn, _params) do
    render(conn, :home, player_session?: not is_nil(Session.grant_id(conn)))
  end
end
