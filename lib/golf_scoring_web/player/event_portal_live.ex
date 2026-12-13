defmodule GolfScoringWeb.Player.EventPortalLive do
  @moduledoc false

  use GolfScoringWeb, :live_view

  alias GolfScoring.Communications
  alias GolfScoring.Scoring
  alias GolfScoringWeb.Player.MessageComponents
  alias GolfScoringWeb.Player.PreRoundConfirmationLive

  @impl true
  def mount(_params, _session, socket) do
    scorecard_path =
      case Scoring.load_assigned_group_scorecard(socket.assigns.current_player_access_grant) do
        {:ok, scorecard} ->
          ~p"/player/events/#{scorecard.event_id}/rounds/#{scorecard.round_id}/groups/#{scorecard.group_id}/scorecard"

        {:error, _reason} ->
          nil
      end

    {:ok,
     socket
     |> assign(:page_title, "Home")
     |> assign(:current_path, ~p"/player")
     |> assign(:scorecard_path, scorecard_path)
     |> load_messages()}
  end

  @impl true
  def handle_event("refresh_messages", _, socket), do: {:noreply, load_messages(socket)}

  def handle_event(action, %{"id" => id}, socket)
      when action in ["mark_seen", "acknowledge"] and is_binary(id) do
    grant = socket.assigns.current_player_access_grant

    result =
      case action do
        "mark_seen" -> Communications.mark_in_app_message_seen(grant, grant.event_id, id)
        "acknowledge" -> Communications.acknowledge_in_app_message(grant, grant.event_id, id)
      end

    {:noreply, load_messages(socket, match?({:error, _}, result))}
  end

  defp load_messages(socket, failed? \\ false) do
    grant = socket.assigns.current_player_access_grant

    case Communications.player_inbox(grant, grant.event_id) do
      {:ok, messages} ->
        assign(socket,
          messages: messages,
          message_error: failed?,
          rounds: Scoring.PlayerRounds.list(grant)
        )

      {:error, _} ->
        assign(socket, messages: nil, message_error: false, rounds: [], scorecard_path: nil)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{player: @current_player_access_grant}}>
      <AppShell.player
        flash={@flash}
        page_title={@page_title}
        current_path={@current_path}
      >
        <section id="player-home" class="space-y-10">
          <div class="space-y-2">
            <h2 class="text-xl font-semibold tracking-tight">Welcome</h2>
            <p class="text-sm text-base-content/80">
              Your player access is active. Live scoring and results will appear here when the event
              opens them for you.
            </p>
          </div>

          <dl
            :if={@rounds == []}
            class="divide-y divide-base-300 rounded-xl border border-base-300 bg-base-100"
          >
            <div class="grid gap-1 px-4 py-3">
              <dt class="text-sm text-base-content/70">Event</dt>
              <dd class="text-base font-medium">Your assigned event</dd>
            </div>
            <div class="grid gap-1 px-4 py-3">
              <dt class="text-sm text-base-content/70">Status</dt>
              <dd class="text-base font-medium">Access confirmed</dd>
            </div>
          </dl>

          <section :if={@rounds != []} id="round-details" class="space-y-5 [overflow-wrap:anywhere]">
            <h2 class="text-xl font-semibold">Your rounds</h2>
            <article :for={row <- @rounds} class="space-y-3 border-t border-base-300 pt-4">
              <PreRoundConfirmationLive.facts row={row} />
              <.link
                :if={row.editable}
                navigate={~p"/player/rounds/#{row.round}/confirm"}
                class="inline-block py-3 font-semibold underline focus-visible:outline-2"
              >Confirm or correct Handicap Index</.link>
              <.link
                :if={row.verification_group}
                id={"verify-round-#{row.round}"}
                href={
                  ~p"/player/events/#{@current_player_access_grant.event_id}/rounds/#{row.round}/groups/#{row.verification_group}/verify"
                }
                class="inline-block min-h-11 py-3 font-semibold underline underline-offset-4 focus-visible:outline-2 focus-visible:outline-offset-2"
              >
                {if row.verification_role == :primary_scorer,
                  do: "Verify the designated verifier’s score",
                  else: "Verify group scores"}
              </.link>
            </article>
          </section>

          <section
            id="player-scorecard"
            class="rounded-xl border border-dashed border-base-300 bg-base-200/30 px-4 py-5"
          >
            <h3 class="text-base font-semibold">Scorecard</h3>
            <p :if={@scorecard_path} class="mt-2 text-sm text-base-content/80">
              Your group is ready for online scoring.
            </p>
            <.link
              :if={@scorecard_path}
              id="player-scorecard-link"
              navigate={@scorecard_path}
              class="mt-4 inline-flex min-h-11 items-center justify-center rounded-lg bg-primary px-4 text-sm font-semibold text-base-content shadow-sm transition hover:brightness-95 active:scale-[0.99] active:brightness-95 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content motion-reduce:transform-none"
            >
              Open group scorecard
            </.link>
            <p :if={!@scorecard_path} class="mt-2 text-sm text-base-content/80">
              Your scorecard will appear here when you are the active scorer for your group and scoring is open.
            </p>
          </section>

          <MessageComponents.inbox messages={@messages} error={@message_error} />

          <section
            id="player-future-leaderboard"
            class="rounded-xl border border-dashed border-base-300 bg-base-200/30 px-4 py-5"
          >
            <h3 class="text-base font-semibold">Leaderboard and results</h3>
            <p class="mt-2 text-sm text-base-content/80">
              Results will be published here when the event makes them available.
            </p>
          </section>
        </section>
      </AppShell.player>
    </Layouts.app>
    """
  end
end
