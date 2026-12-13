defmodule GolfScoringWeb.Admin.FinalizationLive do
  @moduledoc false
  use GolfScoringWeb, :live_view

  alias GolfScoring.Competition
  alias GolfScoring.Scoring.Services.{FinalizationReadiness, FinalizeResults}

  @impl true
  def mount(%{"event_id" => event, "round_id" => round}, _session, socket) do
    socket =
      assign(socket,
        staff: socket.assigns[:current_staffuser],
        event_id: event,
        round_id: round,
        report: nil,
        state: :loading,
        message: nil
      )

    if connected?(socket) do
      Phoenix.PubSub.subscribe(GolfScoring.PubSub, "round:#{round}")
      send(self(), :refresh)
    end

    {:ok, socket}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, refresh(socket)}

  def handle_info({event, %{round_id: id}}, %{assigns: %{round_id: id}} = socket)
      when event in [
             :round_standings_changed,
             :score_query_opened,
             :score_query_escalated,
             :group_hole_submitted,
             :hole_result_corrected,
             :mystery_reveal_changed
           ],
      do: {:noreply, refresh(socket)}

  def handle_info(_, socket), do: {:noreply, socket}

  @impl true
  def handle_event("refresh", _, socket), do: {:noreply, refresh(assign(socket, :message, nil))}
  def handle_event(_, _, %{assigns: %{report: nil}} = socket), do: {:noreply, refresh(socket)}

  def handle_event(action, params, socket) do
    %{staff: staff, report: report} = socket.assigns
    round = report.round

    result =
      case {action, params} do
        {"finalize", _} ->
          FinalizeResults.run(staff, round)

        {"reopen", %{"round" => %{"reason" => reason}}} when is_binary(reason) ->
          Competition.reopen_round(round, String.trim(reason), actor: staff)

        {"close", _} ->
          Competition.close_scoring(round, actor: staff)

        {"side", %{"id" => id, "step" => step}} ->
          update_side(staff, report, id, step)

        _ ->
          {:error, :invalid_request}
      end

    {:noreply, socket |> assign(:message, feedback(result, action)) |> refresh()}
  end

  defp update_side(staff, report, id, step) do
    %{round: round, details: details} = report

    result =
      Enum.find_value(details, fn {_, _, result} -> if result && result.id == id, do: result end)

    case {step, result} do
      {"ready", %{} = side} ->
        Competition.mark_side_ready_to_finalize(staff, round.event_id, round.id, side)

      {"finalize", %{} = side} ->
        Competition.finalize_side_result(staff, round.event_id, round.id, side)

      _ ->
        {:error, :unknown_side}
    end
  end

  defp feedback({:ok, _}, "finalize"), do: "Both leaderboards are now official."

  defp feedback({:ok, _}, "reopen"),
    do: "The round is open for review. Standings are provisional."

  defp feedback({:ok, _}, "close"), do: "Scoring closed."
  defp feedback({:ok, _}, "side"), do: "Side result updated."

  defp feedback({:error, _}, "reopen"),
    do: "Could not reopen the round. Check the event status, your permissions and the reason."

  defp feedback({:error, _}, _),
    do: "No change was made. Review the latest blockers and your permissions."

  defp refresh(socket) do
    %{staff: staff, event_id: event, round_id: round} = socket.assigns

    case FinalizationReadiness.operations(staff, event, round) do
      {:ok, report} -> assign(socket, report: report, state: :ready)
      {:error, _} -> assign(socket, report: nil, state: :unavailable, message: nil)
    end
  end

  defp heading(%{round: %{state: :finalized}}), do: "Official standings"
  defp heading(%{round: %{state: :cancelled}}), do: "Round cancelled"
  defp heading(%{ready?: true}), do: "Ready to finalize"
  defp heading(_), do: "Review required"

  defp guidance(:scoring_not_closed), do: "Finish score entry and close scoring."
  defp guidance(:missing_competition_sides), do: "Set up the competition sides."
  defp guidance(:side_not_terminal), do: "Check and finalize each side result."
  defp guidance(:missing_hole_result), do: "Collect the missing hole scores."
  defp guidance(:verification_required), do: "Ask the verifiers to certify these scores."
  defp guidance(:open_score_query), do: "Resolve the open score queries."
  defp guidance(:scorecard_under_review), do: "Complete the scorecard review."

  defp guidance(:retirement_closure_required),
    do: "Resolve the retired side with the competition manager."

  defp guidance(:eligibility_unresolved),
    do: "Check player eligibility with the competition manager."

  defp guidance(:mystery_reveal_pending),
    do: "Wait for all required groups to finish the Mystery holes."

  defp guidance(:standings_not_reproducible),
    do: "Check both scoring tracks and tie-break settings in round setup."

  defp label({player, hole}), do: "#{player}, hole #{hole}"
  defp label(name), do: name

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        page_title="Round finalization"
        current_staff_user={@staff}
        event_id={@event_id}
        round_id={@round_id}
        current_path={~p"/admin/events/#{@event_id}/rounds/#{@round_id}/finalization"}
      >
        <:page_actions>
          <button
            id="refresh-finalization"
            type="button"
            phx-click="refresh"
            phx-disable-with="Checking…"
            class="min-h-11 border border-base-content px-4 text-sm font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait disabled:opacity-60 focus-visible:outline-2 focus-visible:outline-offset-2"
          >Refresh</button>
        </:page_actions>
        <p :if={@state == :loading} role="status">Checking results…</p>
        <p :if={@state == :unavailable} role="alert">Round finalization is unavailable.</p>
        <section
          :if={@report}
          id="finalization"
          aria-labelledby="publication"
          class="min-w-0 space-y-6"
        >
          <div class="flex flex-wrap items-center justify-between gap-4 border-y border-base-300 py-5">
            <div>
              <h2 id="publication" class="text-2xl font-semibold">{heading(@report)}</h2>
              <p :if={@report.round.state not in [:finalized, :cancelled]} class="mt-1 text-sm">
                Standard and Mystery standings are provisional.
              </p>
            </div>
            <.link
              navigate={~p"/admin/events/#{@event_id}/rounds/#{@round_id}/leaderboard"}
              class="inline-flex min-h-11 items-center underline underline-offset-4 focus-visible:outline-2"
            >View leaderboard</.link>
          </div>
          <p :if={@message} role="status">{@message}</p>
          <%= if @report.round.state == :finalized do %>
            <% ended? = @report.event_state in [:completed, :archived, :cancelled] %>
            <p :if={ended?}>
              The event has ended. This round cannot be reopened.
            </p>
            <.form
              :if={@report.admin? and not ended?}
              for={to_form(%{"reason" => ""}, as: :round)}
              id="reopen-round"
              phx-submit="reopen"
              class="max-w-xl space-y-4 [&_.label]:text-base-content [&_.label]:text-sm"
            >
              <h3 class="text-lg font-semibold">Reopen for review</h3>
              <p>Reopening withdraws official results. Scoring stays closed.</p>
              <.input
                type="textarea"
                id="reopen-reason"
                name="round[reason]"
                value=""
                label="Reason for reopening"
                required
                rows="3"
                class="block w-full border border-base-content bg-base-100 p-3 text-base focus-visible:outline-2 focus-visible:outline-offset-2"
              />
              <button
                type="submit"
                phx-disable-with="Reopening…"
                class="min-h-11 border border-base-content px-5 font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait disabled:opacity-60 focus-visible:outline-2 focus-visible:outline-offset-2"
              >Reopen round</button>
            </.form>
          <% else %>
            <div :if={@report.round.state != :cancelled} class="space-y-5">
              <div :if={@report.details != []} id="blockers" class="divide-y divide-base-300">
                <div
                  :for={{kind, items} <- Enum.sort(Enum.group_by(@report.details, &elem(&1, 0)))}
                  id={"blocker-#{kind}"}
                  class="py-4"
                >
                  <h3 class="font-semibold">{guidance(kind)}</h3>
                  <.link
                    :if={kind in [:open_score_query, :scorecard_under_review]}
                    navigate={~p"/admin/events/#{@event_id}/rounds/#{@round_id}/score-queries"}
                    class="inline-flex min-h-11 items-center underline focus-visible:outline-2"
                  >Review queries</.link>
                  <.link
                    :if={kind in [:missing_competition_sides, :standings_not_reproducible]}
                    navigate={~p"/admin/events/#{@event_id}/rounds/#{@round_id}/setup"}
                    class="inline-flex min-h-11 items-center underline focus-visible:outline-2"
                  >Round setup</.link>
                  <details :if={elem(hd(items), 1)} open={kind == :side_not_terminal}>
                    <summary class="cursor-pointer py-3 text-sm underline underline-offset-4 focus-visible:outline-2">
                      Details ({length(items)})
                    </summary>
                    <ul class="divide-y divide-base-300">
                      <li
                        :for={{_, name, result} <- Enum.sort_by(items, &elem(&1, 1))}
                        class="flex flex-wrap items-center justify-between gap-2 py-2 text-sm"
                      >
                        <span class="min-w-0 break-words">{label(name)}</span>
                        <button
                          :if={result && @report.round.state in [:scoring_open, :scoring_closed]}
                          type="button"
                          phx-click="side"
                          phx-value-id={result.id}
                          phx-value-step={
                            if result.state == :ready_to_finalize, do: "finalize", else: "ready"
                          }
                          phx-disable-with="Checking…"
                          class="min-h-11 border border-base-content px-4 hover:bg-base-200 active:bg-base-300 disabled:cursor-wait disabled:opacity-60 focus-visible:outline-2 focus-visible:outline-offset-2"
                        >
                          {if result.state == :ready_to_finalize,
                            do: "Finalize side",
                            else: "Mark ready"}
                        </button>
                      </li>
                    </ul>
                  </details>
                </div>
              </div>
              <button
                :if={@report.round.state == :scoring_open}
                id="close-scoring"
                type="button"
                phx-click="close"
                data-confirm="Stop new score submissions for this round?"
                phx-disable-with="Closing…"
                class="min-h-11 border border-base-content px-5 font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait disabled:opacity-60 focus-visible:outline-2 focus-visible:outline-offset-2"
              >Close scoring</button>
              <button
                :if={@report.ready? && @report.admin?}
                id="finalize-round"
                type="button"
                phx-click="finalize"
                data-confirm="Publish both leaderboards as official?"
                phx-disable-with="Finalizing…"
                class="min-h-11 bg-base-content px-5 font-semibold text-base-100 hover:opacity-90 active:opacity-80 disabled:cursor-wait disabled:opacity-60 focus-visible:outline-2 focus-visible:outline-offset-2"
              >Finalize round</button>
              <p :if={@report.ready? && !@report.admin?}>An Event Admin can publish the results.</p>
            </div>
          <% end %>
        </section>
      </AppShell.staff>
    </Layouts.app>
    """
  end
end
