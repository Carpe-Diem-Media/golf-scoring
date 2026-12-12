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
        snapshot_at: nil,
        state: :loading
      )

    if connected?(socket) do
      Phoenix.PubSub.subscribe(GolfScoring.PubSub, "round:#{round}")

      if staff = socket.assigns.staff do
        Phoenix.PubSub.subscribe(GolfScoring.PubSub, "staff_access:#{staff.id}")
      end

      send(self(), :refresh)
    end

    {:ok, stream(socket, :snapshots, [])}
  end

  @impl true
  def handle_event("refresh", _params, socket), do: refresh(socket)

  @impl true
  def handle_info(:refresh, socket), do: refresh(socket)
  def handle_info(:staff_access_changed, socket), do: refresh(socket)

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
      {:ok, board} ->
        now = DateTime.utc_now()
        snapshot = %{id: DateTime.to_unix(now, :microsecond), board: board}

        # Streams discard the client diff after rendering, so purging the DOM
        # also removes the last retained copy of the standings.
        {:noreply,
         socket
         |> assign(board: board, state: :ready, snapshot_at: now)
         |> stream(:snapshots, [snapshot], reset: true)}

      {:error, _} ->
        {:noreply,
         socket
         |> assign(board: nil, state: :unavailable, snapshot_at: nil)
         |> stream(:snapshots, [], reset: true)}
    end
  end

  defp status(:loading, _), do: "Loading standings…"
  defp status(:unavailable, _), do: "Standings are unavailable."
  defp status(:ready, timestamp), do: "Updated #{DateTime.to_iso8601(timestamp)}"

  defp scope(nil, _, _), do: nil

  defp scope(staff, event, round) do
    :crypto.hash(:sha256, [staff.id, event, round]) |> Base.url_encode64(padding: false)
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
        <div id="round-leaderboard" class="space-y-4" data-scope={scope(@staff, @event_id, @round_id)}>
          <div class="flex flex-wrap items-center justify-between gap-3">
            <p id="standings-status" role="status" class="text-sm font-semibold tabular-nums">
              {status(@state, @snapshot_at)}
            </p>
            <button
              id="refresh-standings"
              type="button"
              phx-click="refresh"
              phx-disable-with="Refreshing…"
              class="min-h-11 rounded-lg border border-base-content px-4 py-2 text-sm font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait disabled:bg-base-200 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
            >Refresh</button>
          </div>
          <div id="standings-snapshots" phx-update="stream">
            <div
              :for={{id, %{board: board}} <- @streams.snapshots}
              id={id}
              phx-hook="LeaderboardCache"
              data-snapshot-at={DateTime.to_iso8601(@snapshot_at)}
              data-scope={scope(@staff, @event_id, @round_id)}
              data-tracks="standard-mystery-v1"
              class="space-y-8"
            >
              <p>{Components.publication(board)} standings</p>
              <p :if={board.standard == []} role="status">
                There are no sides in these standings.
              </p>
              <%= if board.standard != [] do %>
                <section aria-labelledby="mystery-heading" class="space-y-4">
                  <h2 id="mystery-heading" class="text-xl font-semibold">Mystery</h2>
                  <p :if={board.pending_message} id="mystery-pending" role="status">
                    {board.pending_message}
                  </p>
                  <Components.standings
                    id="mystery-standings"
                    caption={"#{Components.publication(board)} Mystery standings"}
                    rows={board.mystery}
                  />
                </section>
                <section aria-labelledby="standard-heading" class="space-y-4">
                  <h2 id="standard-heading" class="text-xl font-semibold">Standard Better-Ball</h2>
                  <Components.standings
                    id="standard-standings"
                    caption={"#{Components.publication(board)} Standard standings"}
                    rows={board.standard}
                  />
                </section>
              <% end %>
            </div>
          </div>
        </div>
      </AppShell.staff>
    </Layouts.app>
    """
  end
end
