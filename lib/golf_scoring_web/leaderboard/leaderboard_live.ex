defmodule GolfScoringWeb.Leaderboard.LeaderboardLive do
  @moduledoc false
  use GolfScoringWeb, :live_view

  alias GolfScoring.Scoring
  alias GolfScoringWeb.Leaderboard.Components

  @impl true
  def mount(%{"event_id" => event, "round_id" => round}, _session, socket) do
    socket =
      assign(socket,
        staff: socket.assigns[:current_staffuser],
        event_id: event,
        round_id: round,
        board: nil,
        state: :loading
      )

    if connected?(socket) do
      Phoenix.PubSub.subscribe(GolfScoring.PubSub, "round:#{round}")
      send(self(), :refresh)
    end

    {:ok, socket}
  end

  @impl true
  def handle_event("refresh", _params, socket), do: refresh(socket)

  @impl true
  def handle_info(:refresh, socket), do: refresh(socket)

  def handle_info({event, %{round_id: id}}, %{assigns: %{round_id: id}} = socket)
      when event in [
             :round_standings_changed,
             :mystery_reveal_changed,
             :group_hole_submitted,
             :score_query_opened,
             :score_query_escalated,
             :hole_result_corrected
           ],
      do: refresh(socket)

  def handle_info(_, socket), do: {:noreply, socket}

  defp refresh(socket) do
    %{staff: staff, event_id: event, round_id: round} = socket.assigns

    case Scoring.load_leaderboard_for_staff(staff, event, round) do
      {:ok, board} -> {:noreply, assign(socket, board: board, state: :ready)}
      {:error, _} -> {:noreply, assign(socket, board: nil, state: :unavailable)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        page_title="Leaderboard"
        current_staff_user={@staff}
        current_path={~p"/admin/events/#{@event_id}/rounds/#{@round_id}/leaderboard"}
        event_id={@event_id}
        round_id={@round_id}
      >
        <div id="round-leaderboard" class="space-y-8">
          <div class="flex flex-wrap items-center justify-between gap-3">
            <p :if={@board} role="status">{Components.publication(@board)} standings</p>
            <button
              id="refresh-standings"
              type="button"
              phx-click="refresh"
              phx-disable-with="Refreshing…"
              class="min-h-11 rounded-lg border border-base-content px-4 py-2 text-sm font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait disabled:bg-base-200 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
            >Refresh</button>
          </div>
          <p :if={@state == :loading} role="status">Loading standings…</p>
          <p :if={@state == :unavailable} role="status">Standings are unavailable.</p>
          <p :if={@board && @board.standard == []} role="status">
            There are no sides in these standings.
          </p>
          <%= if @board && @board.standard != [] do %>
            <section aria-labelledby="mystery-heading" class="space-y-4">
              <h2 id="mystery-heading" class="text-xl font-semibold">Mystery</h2>
              <p :if={@board.pending_message} id="mystery-pending" role="status">
                {@board.pending_message}
              </p>
              <Components.standings
                id="mystery-standings"
                caption={"#{Components.publication(@board)} Mystery standings"}
                rows={@board.mystery}
              />
            </section>
            <section aria-labelledby="standard-heading" class="space-y-4">
              <h2 id="standard-heading" class="text-xl font-semibold">Standard Better-Ball</h2>
              <Components.standings
                id="standard-standings"
                caption={"#{Components.publication(@board)} Standard standings"}
                rows={@board.standard}
              />
            </section>
          <% end %>
        </div>
      </AppShell.staff>
    </Layouts.app>
    """
  end
end
