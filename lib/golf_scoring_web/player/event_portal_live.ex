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
        scorecard_path={@scorecard_path}
      >
        <section id="player-home" class="space-y-6">
          <section id="player-scorecard" class="rounded-2xl bg-fairway-soft p-5 text-fairway">
            <p class="text-sm font-medium">Your player access is active</p>
            <h2 class="mt-1 text-2xl font-semibold tracking-tight">
              {if @scorecard_path, do: "Group scorecard", else: "Your event"}
            </h2>
            <.link
              :if={@scorecard_path}
              id="player-scorecard-link"
              navigate={@scorecard_path}
              class="course-action mt-4 flex w-full items-center justify-between gap-3"
            >
              Open group scorecard <.icon name="hero-arrow-right" class="size-5" />
            </.link>
            <p :if={@rounds == []} class="mt-2">Your rounds will appear here once assigned.</p>
            <p :if={!@scorecard_path && @rounds != []} class="mt-2 text-sm">
              Only the active group scorer can enter scores while scoring is open.
            </p>
          </section>

          <section :if={@rounds != []} id="round-details" class="space-y-5 [overflow-wrap:anywhere]">
            <h2 class="text-xl font-semibold">Your rounds</h2>
            <article :for={row <- @rounds} class="course-panel space-y-3">
              <PreRoundConfirmationLive.facts row={row} />
              <.link
                :if={row.editable}
                navigate={~p"/player/rounds/#{row.round}/confirm"}
                class="course-secondary block text-center"
              >Confirm or correct Handicap Index</.link>
              <.link
                :if={row.verification_group}
                id={"verify-round-#{row.round}"}
                href={
                  ~p"/player/events/#{@current_player_access_grant.event_id}/rounds/#{row.round}/groups/#{row.verification_group}/verify"
                }
                class="course-secondary block text-center"
              >
                {if row.verification_role == :primary_scorer,
                  do: "Verify the designated verifier’s score",
                  else: "Verify group scores"}
              </.link>
            </article>
          </section>

          <MessageComponents.inbox messages={@messages} error={@message_error} />

          <section
            id="player-future-leaderboard"
            class="border-t border-line pt-4"
          >
            <h3 class="text-base font-semibold">Leaderboard and results</h3>
            <p class="mt-2 text-sm text-base-content/80">
              Ask event staff for official results.
            </p>
          </section>
        </section>
      </AppShell.player>
    </Layouts.app>
    """
  end
end
