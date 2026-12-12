defmodule GolfScoringWeb.Admin.StandardStandingsLive do
  @moduledoc false
  use GolfScoringWeb, :live_view

  alias GolfScoring.Scoring
  alias GolfScoringWeb.Leaderboard.Components

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:staff, socket.assigns[:current_staffuser]) |> assign(:rows, [])}
  end

  @impl true
  def handle_params(
        %{"event_id" => event, "round_id" => round, "scoring_track_id" => track},
        _uri,
        socket
      ) do
    scope = {event, round, track}
    if connected?(socket), do: send(self(), {:load_standings, scope})

    {:noreply,
     socket
     |> assign(:scope, scope)
     |> assign(:event_id, event)
     |> assign(:round_id, round)
     |> assign(
       :current_path,
       ~p"/admin/events/#{event}/rounds/#{round}/standard-standings/#{track}"
     )
     |> assign(:state, :loading)
     |> assign(:rows, [])}
  end

  @impl true
  def handle_info({:load_standings, scope}, %{assigns: %{scope: scope}} = socket),
    do: {:noreply, load(socket)}

  def handle_info({:load_standings, _scope}, socket), do: {:noreply, socket}

  @impl true
  def handle_event("refresh", _params, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {event, round, track} = socket.assigns.scope

    case Scoring.load_standard_standings_for_staff(socket.assigns.staff, event, round, track) do
      {:ok, []} -> socket |> assign(:rows, []) |> assign(:state, :empty)
      {:ok, rows} -> socket |> assign(:rows, rows) |> assign(:state, :ready)
      {:error, _} -> socket |> assign(:rows, []) |> assign(:state, :unavailable)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <AppShell.staff
        flash={@flash}
        page_title="Standard standings"
        current_staff_user={@staff}
        current_path={@current_path}
        event_id={@event_id}
        round_id={@round_id}
      >
        <section class="space-y-5" aria-label="Provisional standings">
          <div class="flex flex-wrap items-center justify-between gap-3">
            <p>Provisional</p>
            <button
              id="refresh-standings"
              type="button"
              phx-click="refresh"
              class="min-h-11 rounded-lg border border-base-content px-4 py-2 text-sm font-semibold hover:bg-base-200 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
            >Refresh</button>
          </div>
          <p :if={@state == :loading} id="standings-loading" role="status">Loading standings...</p>
          <p :if={@state == :empty} id="standings-empty" role="status">
            There are no sides in these standings.
          </p>
          <p :if={@state == :unavailable} id="standings-unavailable" role="status">
            Standings are unavailable.
          </p>
          <Components.standings
            :if={@state == :ready}
            id="standings"
            caption="Provisional Standard standings"
            rows={@rows}
          />
        </section>
      </AppShell.staff>
    </Layouts.app>
    """
  end
end
