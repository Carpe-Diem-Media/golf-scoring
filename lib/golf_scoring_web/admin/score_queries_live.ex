defmodule GolfScoringWeb.Admin.ScoreQueriesLive do
  @moduledoc false
  use GolfScoringWeb, :live_view

  alias GolfScoring.Scoring

  @impl true
  def mount(%{"event_id" => event_id, "round_id" => round_id}, _session, socket) do
    {:ok,
     socket
     |> assign(:blockers_only, false)
     |> assign(:staff, socket.assigns[:current_staffuser])
     |> assign(:event_id, event_id)
     |> assign(:round_id, round_id)
     |> assign(:current_path, ~p"/admin/events/#{event_id}/rounds/#{round_id}/score-queries")
     |> assign(:next_cursor, nil)
     |> assign(:available?, false)
     |> assign(:empty?, true)
     |> assign(:loaded, %{})
     |> assign(:selection, nil)
     |> assign(:message, nil)
     |> assign(:reason_form, to_form(%{"reason" => ""}, as: :decision))
     |> stream(:queries, [])
     |> refresh()}
  end

  @impl true
  def handle_event("find_scores", params, socket) do
    socket = socket |> refresh() |> assign(:message, nil)
    assigns = socket.assigns

    with true <- assigns.available?,
         {:ok, hole} <- parse_score(params["hole"]),
         [_ | _] = scores <-
           Scoring.list_query_scores(assigns.staff, assigns.event_id, assigns.round_id, hole) do
      {:noreply, assign(socket, lookup: %{hole: hole, scores: scores})}
    else
      false ->
        {:noreply, socket}

      :error ->
        {:noreply, assign(socket, :message, "Enter a positive hole number.")}

      [] ->
        {:noreply, assign(socket, :message, "No scores are available for review on this hole.")}
    end
  end

  def handle_event(
        "open_query",
        params,
        %{assigns: %{lookup: %{scores: scores}} = assigns} = socket
      ) do
    result = Enum.find(scores, &(result_key(&1) == params["result"]))
    reason = params["reason"]

    cond do
      is_nil(result) ->
        {:noreply, assign(socket, :message, "Choose a recorded score.")}

      not valid_reason?(reason) ->
        {:noreply, assign(socket, :message, validation_message(reason))}

      true ->
        command = %{
          hole_result_id: result.id,
          expected_revision: result.revision,
          reason: String.trim(reason)
        }

        response =
          Scoring.query_hole_result(assigns.staff, assigns.event_id, assigns.round_id, command)

        {:noreply, socket |> assign(:message, opening_message(response)) |> refresh()}
    end
  end

  def handle_event("open_query", _, socket), do: {:noreply, refresh(socket)}

  def handle_event("toggle_blockers", _, socket) do
    {:noreply, socket |> update(:blockers_only, &(!&1)) |> assign(:message, nil) |> refresh()}
  end

  def handle_event("refresh", _params, socket), do: {:noreply, refresh(socket)}

  def handle_event("load_more", _params, %{assigns: %{next_cursor: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("load_more", _params, socket) do
    {:noreply, load(socket, [cursor: socket.assigns.next_cursor], false)}
  end

  def handle_event("select_decision", %{"id" => id, "decision" => decision}, socket)
      when decision in ["resolve", "dismiss", "correct"] do
    case socket.assigns.loaded[id] do
      %{status: status, stale?: false, current_outcome: outcome} = query
      when status in [:open, :escalated] and (decision != "correct" or outcome == :holed_out) ->
        selection = %{query: query, decision: decision}

        {:noreply,
         socket
         |> assign(:lookup, nil)
         |> assign(:selection, selection)
         |> assign(:message, nil)
         |> assign(:reason_form, to_form(%{"reason" => ""}, as: :decision))}

      _ ->
        {:noreply,
         socket
         |> assign(:selection, nil)
         |> assign(:message, "This decision is unavailable. Refresh and review the query.")}
    end
  end

  def handle_event("select_decision", _params, socket),
    do: {:noreply, assign(socket, :selection, nil)}

  def handle_event("cancel_decision", _params, socket),
    do: {:noreply, socket |> maybe_clear_selection(true) |> assign(:message, nil)}

  def handle_event(
        "confirm_decision",
        %{"decision" => %{"reason" => reason} = params},
        %{assigns: %{selection: %{query: query, decision: decision}}} = socket
      ) do
    if valid_reason?(reason) and valid_score?(decision, params, query) do
      command = %{
        score_query_id: query.id,
        expected_revision: query.recorded_revision,
        reason: String.trim(reason)
      }

      command = correction_command(command, decision, params)
      result = decide(socket, decision, command)

      case result do
        {:ok, result} ->
          {:noreply, socket |> assign(:message, success_message(decision, result)) |> refresh()}

        {:error, :not_found_or_forbidden} ->
          {:noreply, unavailable(socket)}

        {:error, :stale_revision} ->
          {:noreply,
           socket
           |> assign(
             :message,
             "The score revision changed. Review the current information before trying again."
           )
           |> refresh()}

        {:error, _} ->
          {:noreply,
           socket
           |> assign(
             :message,
             "The query or its review state changed. Review the current information before trying again."
           )
           |> refresh()}
      end
    else
      {:noreply,
       socket
       |> assign(:message, validation_message(reason))
       |> assign(
         :reason_form,
         to_form(
           %{
             "reason" => if(is_binary(reason) and String.valid?(reason), do: reason, else: ""),
             "new_gross_strokes" => safe_score(params)
           },
           as: :decision
         )
       )}
    end
  end

  def handle_event("confirm_decision", _params, socket),
    do: {:noreply, assign(socket, :selection, nil)}

  defp result_key(score), do: "#{score.id}:#{score.revision}"

  defp opening_message({:ok, %{notification: :ok}}), do: "Query opened."
  defp opening_message({:ok, _}), do: "Query opened. Notification delivery failed."

  defp opening_message({:error, :stale_revision}),
    do: "The score changed. Find the current score and try again."

  defp opening_message({:error, :unresolved_score_query}),
    do: "This score is already under review."

  defp opening_message({:error, _}),
    do: "Could not open the query. Check the scorecard and round status."

  defp decide(socket, decision, command) do
    case decision do
      "resolve" ->
        Scoring.resolve_score_query_no_change(
          socket.assigns.staff,
          socket.assigns.event_id,
          socket.assigns.round_id,
          command
        )

      "correct" ->
        Scoring.resolve_score_query_with_correction(
          socket.assigns.staff,
          socket.assigns.event_id,
          socket.assigns.round_id,
          command
        )

      "dismiss" ->
        Scoring.dismiss_score_query(
          socket.assigns.staff,
          socket.assigns.event_id,
          socket.assigns.round_id,
          command
        )
    end
  rescue
    _ -> {:error, :unavailable}
  end

  defp validation_message(reason) do
    if valid_reason?(reason),
      do: "Enter a different positive whole score within the supported range.",
      else: "Enter a reason of at most 4096 bytes."
  end

  defp valid_score?("correct", params, query) do
    case parse_score(Map.get(params, "new_gross_strokes")) do
      {:ok, value} -> value != query.current_gross_strokes
      :error -> false
    end
  end

  defp valid_score?(_, _, _), do: true

  defp parse_score(value) when is_binary(value) do
    digits = String.trim_leading(value, "0")

    if digits != "" and byte_size(digits) <= 10 and String.match?(digits, ~r/\A[0-9]+\z/) do
      case Integer.parse(digits) do
        {score, ""} when score <= 2_147_483_647 -> {:ok, score}
        _ -> :error
      end
    else
      :error
    end
  end

  defp parse_score(_), do: :error

  defp safe_score(params) do
    case Map.get(params, "new_gross_strokes") do
      value when is_binary(value) -> if String.valid?(value), do: value, else: ""
      _ -> ""
    end
  end

  defp correction_command(command, "correct", params) do
    {:ok, score} = parse_score(Map.get(params, "new_gross_strokes"))
    Map.put(command, :new_gross_strokes, score)
  end

  defp correction_command(command, _, _), do: command

  defp success_message("correct", %{notification: :ok}),
    do: "Score corrected. The new revision requires verification."

  defp success_message("correct", _),
    do: "Score corrected. The new revision requires verification. Notification delivery failed."

  defp success_message(_, _), do: "Decision recorded."

  defp maybe_clear_selection(socket, true) do
    socket
    |> assign(:selection, nil)
    |> assign(:reason_form, to_form(%{"reason" => ""}, as: :decision))
  end

  defp maybe_clear_selection(socket, false), do: socket

  defp valid_reason?(reason),
    do:
      is_binary(reason) and byte_size(reason) <= 4096 and String.valid?(reason) and
        String.trim(reason) != ""

  defp refresh(socket), do: socket |> assign(:lookup, nil) |> load([], true)

  defp load(socket, opts, reset?) do
    result =
      try do
        Scoring.load_staff_score_query_review(
          socket.assigns.staff,
          socket.assigns.event_id,
          socket.assigns.round_id,
          Keyword.put(opts, :blockers_only, socket.assigns.blockers_only)
        )
      rescue
        _ -> {:error, :unavailable}
      end

    case result do
      {:ok, page} ->
        loaded = if reset?, do: %{}, else: socket.assigns.loaded

        loaded =
          Enum.reduce(page.items, loaded, fn query, acc ->
            Map.put(
              acc,
              query.id,
              Map.take(query, [
                :id,
                :status,
                :stale?,
                :recorded_revision,
                :player_name,
                :display_hole_number,
                :current_outcome,
                :current_gross_strokes
              ])
            )
          end)

        socket
        |> assign(:loaded, loaded)
        |> maybe_clear_selection(reset?)
        |> assign(:available?, true)
        |> assign(:blocker_count, page.blocker_count)
        |> assign(:next_cursor, page.next_cursor)
        |> assign(:empty?, reset? and page.items == [])
        |> stream(:queries, page.items, reset: reset?)

      {:error, _} ->
        unavailable(socket)
    end
  end

  defp unavailable(socket) do
    socket
    |> assign(:available?, false)
    |> assign(:next_cursor, nil)
    |> assign(:empty?, true)
    |> assign(:loaded, %{})
    |> assign(:selection, nil)
    |> assign(:lookup, nil)
    |> assign(:message, nil)
    |> assign(:reason_form, to_form(%{"reason" => ""}, as: :decision))
    |> stream(:queries, [], reset: true)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        page_title="Score queries"
        current_staff_user={@staff}
        current_path={@current_path}
        event_id={@event_id}
        round_id={@round_id}
      >
        <section :if={!@available?} id="queries-unavailable" role="status">
          <p>Score queries are unavailable for this round.</p>
        </section>
        <section :if={@available?} id="score-query-review" class="space-y-5">
          <div class="flex flex-wrap items-center justify-between gap-3">
            <div id="query-blockers">
              <p role="status" class="text-lg font-semibold">{blocker_summary(@blocker_count)}</p>
              <.link
                navigate={~p"/admin/events/#{@event_id}/rounds/#{@round_id}/finalization"}
                class="inline-flex min-h-11 items-center underline underline-offset-4 focus-visible:outline-2"
              >Review round finalization</.link>
            </div>
            <div class="flex flex-wrap gap-2">
              <button
                :if={@blocker_count > 0 || @blockers_only}
                id="toggle-query-blockers"
                type="button"
                phx-click="toggle_blockers"
                class="min-h-11 border border-base-content px-4 py-2 text-sm font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait focus-visible:outline-2 focus-visible:outline-offset-2"
              >
                {if @blockers_only, do: "Show all queries", else: "Show blockers only"}
              </button>
              <button
                type="button"
                id="refresh-queries"
                phx-click="refresh"
                class="min-h-11 border border-base-content px-4 py-2 text-sm font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
              >Refresh</button>
            </div>
          </div>
          <section
            :if={!@selection}
            aria-labelledby="new-query-heading"
            class="space-y-3 border-y border-base-300 py-4 [&_.label]:text-base-content"
          >
            <h2 id="new-query-heading" class="font-semibold">Open a score query</h2>
            <.form
              :if={!@lookup}
              for={%{}}
              id="find-scores"
              phx-submit="find_scores"
              class="flex flex-wrap items-end gap-3"
            >
              <.input
                name="hole"
                id="query-hole"
                value={nil}
                type="number"
                label="Hole number"
                min="1"
                required
                class="w-full max-w-44 rounded-lg border border-base-content bg-base-100 px-3 py-2 focus-visible:outline-2 focus-visible:outline-offset-2"
              />
              <button
                type="submit"
                phx-disable-with="Finding scores…"
                class="min-h-11 rounded-lg border border-base-content px-4 py-2 font-semibold focus-visible:outline-2 focus-visible:outline-offset-2"
              >Find scores</button>
            </.form>
            <.form :if={@lookup} for={%{}} id="open-query" phx-submit="open_query" class="space-y-3">
              <fieldset>
                <legend class="font-semibold">Recorded scores for hole {@lookup.hole}</legend>
                <label
                  :for={result <- @lookup.scores}
                  class="flex min-h-11 cursor-pointer items-center gap-3 py-2 [overflow-wrap:anywhere]"
                >
                  <input
                    type="radio"
                    name="result"
                    value={result_key(result)}
                    required
                    class="size-5 shrink-0 accent-base-content focus-visible:outline-2 focus-visible:outline-offset-2"
                  />
                  <span class="text-balance">{result.player_name} (group {result.group}), {score(
                    result
                  )}, revision {result.revision}</span>
                </label>
              </fieldset>
              <.input
                name="reason"
                id="query-reason"
                value={nil}
                type="textarea"
                label="Query reason"
                required
                class="w-full rounded-lg border border-base-content bg-base-100 px-3 py-2 focus-visible:outline-2 focus-visible:outline-offset-2"
              />
              <button
                type="submit"
                phx-disable-with="Opening…"
                class="min-h-11 rounded-lg border border-base-content px-4 py-2 font-semibold focus-visible:outline-2 focus-visible:outline-offset-2"
              >Open query</button>
              <button
                type="button"
                phx-click="refresh"
                class="min-h-11 px-4 py-2 underline underline-offset-4 focus-visible:outline-2 focus-visible:outline-offset-2"
              >Cancel</button>
            </.form>
          </section>
          <p :if={@message} id="decision-message" role="status">{@message}</p>
          <section
            :if={@selection}
            aria-labelledby="decision-heading"
            class="space-y-3 border border-base-300 p-4 [overflow-wrap:anywhere] [&_.label]:text-base-content"
          >
            <h2 id="decision-heading" class="font-semibold">
              Confirm {decision_label(@selection.decision)}
            </h2>
            <p>
              {@selection.query.player_name}, hole {@selection.query.display_hole_number}: {score(
                @selection.query
              )}, revision {@selection.query.recorded_revision}
            </p>
            <.form
              for={@reason_form}
              id="decision-form"
              phx-submit="confirm_decision"
              class="space-y-3"
            >
              <.input
                :if={@selection.decision == "correct"}
                field={@reason_form[:new_gross_strokes]}
                type="text"
                inputmode="numeric"
                label="Corrected gross strokes"
                class="w-full rounded-lg border border-base-content bg-base-100 px-3 py-2 text-base-content focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
                required
              />
              <.input
                field={@reason_form[:reason]}
                type="textarea"
                label="Decision reason"
                class="w-full rounded-lg border border-base-content bg-base-100 px-3 py-2 text-base-content focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
                required
              />
              <button
                type="submit"
                class="min-h-11 rounded-lg border border-base-content px-4 py-2 font-semibold focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
              >Confirm decision</button>
              <button
                type="button"
                phx-click="cancel_decision"
                class="min-h-11 rounded-lg border border-base-content px-4 py-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
              >Cancel</button>
            </.form>
          </section>
          <p :if={@empty?} id="queries-empty">
            {if @blockers_only,
              do: "No unresolved queries remain.",
              else: "There are no score queries for this round."}
          </p>
          <ul
            id="score-queries"
            phx-update="stream"
            class="divide-y divide-base-300 border-y border-base-300"
          >
            <li
              :for={{dom_id, query} <- @streams.queries}
              id={dom_id}
              class="space-y-2 py-4 [overflow-wrap:anywhere]"
            >
              <div class="flex flex-wrap justify-between gap-2">
                <h2 class="font-semibold">{query.player_name} · Hole {query.display_hole_number}</h2>
                <p class="font-semibold">{label(query.status)}</p>
              </div>
              <p>Current score: {score(query)}</p>
              <p>Query reason: {query.reason}</p>
              <p>
                Query revision: {query.recorded_revision}; current result revision: {query.current_revision}
              </p>
              <p :if={query.stale?}>This query refers to an earlier result revision.</p>
              <p>Current verification: {label(query.verification_status)}</p>
              <p :if={query.historical_verification_status}>
                Historical verification: {label(query.historical_verification_status)}
              </p>
              <div
                :if={query.status in [:open, :escalated] and !query.stale?}
                class="flex flex-wrap gap-2"
              >
                <button
                  type="button"
                  phx-click="select_decision"
                  phx-value-id={query.id}
                  phx-value-decision="resolve"
                  aria-label={"Resolve without score change for #{query.player_name}, hole #{query.display_hole_number}"}
                  class="min-h-11 rounded-lg border border-base-content px-4 py-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
                >Resolve without score change</button>
                <button
                  :if={query.current_outcome == :holed_out}
                  type="button"
                  phx-click="select_decision"
                  phx-value-id={query.id}
                  phx-value-decision="correct"
                  aria-label={"Resolve with score correction for #{query.player_name}, hole #{query.display_hole_number}"}
                  class="min-h-11 rounded-lg border border-base-content px-4 py-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
                >Resolve with score correction</button>
                <button
                  type="button"
                  phx-click="select_decision"
                  phx-value-id={query.id}
                  phx-value-decision="dismiss"
                  aria-label={"Dismiss query for #{query.player_name}, hole #{query.display_hole_number}"}
                  class="min-h-11 rounded-lg border border-base-content px-4 py-2 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
                >Dismiss</button>
              </div>
              <div :if={query.status in [:resolved, :dismissed]}>
                <p :if={query.original_strokes} class="font-semibold">
                  Score corrected from {query.original_strokes} to {query.corrected_strokes} strokes
                </p>
                <p>Resolution reason: {query.resolution_reason}</p>
                <p>Recorded at: {to_string(query.resolved_at)}</p>
                <p :if={query.resolved_by_staff_user_id}>
                  Recorded by staff: {query.resolved_by_staff_user_id}
                </p>
                <p :if={query.resolved_by_round_entry_id}>
                  Recorded by player entry: {query.resolved_by_round_entry_id}
                </p>
              </div>
            </li>
          </ul>
          <button
            :if={@next_cursor}
            type="button"
            id="load-more-queries"
            phx-click="load_more"
            class="min-h-11 border border-base-content px-4 py-2 text-sm font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-base-content"
          >Load more</button>
        </section>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp blocker_summary(0), do: "No queries block finalization"
  defp blocker_summary(1), do: "1 query blocks finalization"
  defp blocker_summary(count), do: "#{count} queries block finalization"

  defp decision_label("resolve"), do: "resolve without score change"
  defp decision_label("dismiss"), do: "dismissal"
  defp decision_label("correct"), do: "score correction"

  defp score(%{current_outcome: :picked_up}), do: "Picked up"
  defp score(%{current_gross_strokes: strokes}), do: "#{strokes} strokes"

  defp label(value),
    do: value |> Atom.to_string() |> String.replace("_", " ") |> String.capitalize()
end
