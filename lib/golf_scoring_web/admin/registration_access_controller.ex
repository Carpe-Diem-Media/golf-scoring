defmodule GolfScoringWeb.Admin.RegistrationAccessController do
  use GolfScoringWeb, :controller
  alias GolfScoring.Accounts
  alias GolfScoring.Competition.Registration

  # Keep the bearer link out of server-side LiveView assigns, flash and browser caches.
  def create(conn, %{
        "event_id" => event,
        "round_id" => round,
        "entry" => entry,
        "grant" => expected
      }) do
    actor = conn.assigns.current_staff_user
    path = ~p"/admin/events/#{event}/rounds/#{round}/registration"

    conn =
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")

    with %{rows: rows} <- Registration.load(actor, event, round),
         %{entry: e, name: name, grant: grant} <- Enum.find(rows, &(&1.entry.id == entry)),
         true <- Registration.grant_version(grant) == expected,
         {:ok, %{token: token}} <- issue(actor, e, grant) do
      conn
      |> put_view(GolfScoringWeb.Admin.RegistrationAccessHTML)
      |> render(:show, link: url(~p"/player/access?#{[token: token]}"), player: name, path: path)
    else
      _ ->
        conn
        |> put_flash(
          :error,
          "Access could not be updated. Check the current entry and try again."
        )
        |> redirect(to: path)
    end
  end

  def create(conn, _), do: send_resp(conn, :bad_request, "Invalid request.")

  defp issue(actor, e, nil), do: Accounts.issue_player_access(actor, e.event_id, e.player_id)

  defp issue(actor, e, grant),
    do: Accounts.reissue_player_access(actor, e.event_id, e.player_id, grant)
end

defmodule GolfScoringWeb.Admin.RegistrationAccessHTML do
  use GolfScoringWeb, :html

  def show(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @conn.assigns.current_staff_user}}>
      <main
        id="access-result"
        class="course-panel mx-auto my-10 max-w-xl space-y-5 [overflow-wrap:anywhere]"
      >
        <h1 class="text-2xl font-semibold">Player access for {@player}</h1>
        <p>
          Copy this private link now. It appears only on this page. Share it only with this player.
        </p>
        <.input
          type="text"
          id="player-link"
          name="player-link"
          label="Event access link"
          readonly
          value={@link}
          class="course-control"
        />
        <div class="flex flex-wrap items-center gap-3">
          <button type="button" id="copy-player-link" class="course-action">Copy private link</button>
          <.link href={@path} class="course-secondary">Return to registration</.link>
        </div>
        <p id="copy-link-status" role="status"></p>
      </main>
    </Layouts.app>
    """
  end
end
