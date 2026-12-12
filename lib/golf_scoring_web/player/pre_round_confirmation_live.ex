defmodule GolfScoringWeb.Player.PreRoundConfirmationLive do
  use GolfScoringWeb, :live_view
  alias GolfScoring.Scoring
  alias GolfScoring.Scoring.PlayerRounds

  @impl true
  def mount(%{"round_id" => round}, _, socket) do
    {:ok,
     socket
     |> assign(round: round, notice: nil, path: ~p"/player/rounds/#{round}/confirm")
     |> reload()}
  end

  defp reload(socket) do
    a = socket.assigns

    row =
      a.current_player_access_grant |> PlayerRounds.list() |> Enum.find(&(&1.round == a.round))

    assign(socket, :row, row)
  end

  @impl true
  def handle_event("confirm", %{"index" => value}, socket) when is_binary(value) do
    a = socket.assigns

    result =
      with %{editable: true} = row <- a.row,
           true <- Regex.match?(~r/\A-?\d{1,2}(\.\d)?\z/, value) do
        Scoring.confirm_handicap_input_for_player_grant(
          a.current_player_access_grant.id,
          row.round,
          row.entry,
          %{source_handicap_index: Decimal.new(value), expected_version: row.version}
        )
      end

    notice =
      if match?({:ok, _}, result),
        do: "Handicap Index confirmed.",
        else: "Check the index and round status. Ask registration for help if it is locked."

    {:noreply, socket |> assign(:notice, notice) |> reload()}
  end

  def handle_event(_, _, socket), do: {:noreply, reload(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{player: @current_player_access_grant}}>
      <AppShell.player flash={@flash} page_title="Confirm handicap" current_path={@path}>
        <section
          id="confirmation"
          class="max-w-xl space-y-5 [overflow-wrap:anywhere] [&_.label]:text-base-content"
        >
          <p :if={!@row} role="alert">Round details are unavailable.</p>
          <p :if={@row && @notice} role="status">{@notice}</p>
          <h2 :if={@row} class="sr-only">Round details</h2>
          <.facts :if={@row} row={@row} />
          <form :if={@row && @row.editable} id="confirm-index" phx-submit="confirm" class="space-y-4">
            <.input
              type="number"
              name="index"
              id="handicap-index"
              label="Handicap Index"
              step="0.1"
              value={to_string(@row.index)}
              required
              class="block w-full min-h-11 rounded border border-current bg-base-100 px-3 focus-visible:outline-2"
            />
            <p>
              Check or correct your index before play. If you have no official index or your tee is wrong, ask registration for help.
            </p>
            <button
              class="min-h-11 cursor-pointer rounded border border-current px-4 py-2 font-semibold hover:bg-base-200 focus-visible:outline-2"
              phx-disable-with="Saving…"
            >Confirm Handicap Index</button>
          </form>
          <p :if={@row && !@row.editable}>Contact registration for any changes.</p>
          <.link navigate={~p"/player"} class="inline-block py-3 underline focus-visible:outline-2">Player home</.link>
        </section>
      </AppShell.player>
    </Layouts.app>
    """
  end

  attr :row, :map, required: true

  def facts(assigns) do
    ~H"""
    <div class="space-y-2">
      <h3 class="text-lg font-semibold">{@row.course}</h3>
      <p>{@row.name} · {Phoenix.Naming.humanize(@row.registration)}</p>
      <p :if={@row.start}>Start {@row.start}</p>
      <p :if={!@row.tee}>Tee assignment pending</p>
      <div :if={@row.tee}>
        <p>Assigned tee: {@row.tee} ({@row.profile})</p>
        <p>Course rating {to_string(@row.rating)}, slope {@row.slope}, par {@row.par}</p>
      </div>
      <p :if={@row.deemed}>Committee handicap basis: {to_string(@row.deemed)}</p>
      <p :if={!@row.deemed}>Handicap Index: {to_string(@row.index || "Pending")}</p>
      <p :if={@row.confirmed}>Handicap confirmed</p>
      <p :if={@row.allowance}>Handicap allowance: {@row.allowance}%</p>
      <p>Course Handicap: {@row.course_handicap || "Pending"}</p>
      <p>Playing Handicap: {@row.playing || "Pending"}</p>
    </div>
    """
  end
end
