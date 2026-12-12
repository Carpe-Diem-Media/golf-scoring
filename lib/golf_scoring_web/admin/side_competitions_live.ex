defmodule GolfScoringWeb.Admin.SideCompetitionsLive do
  @moduledoc false
  use GolfScoringWeb, :live_view

  alias GolfScoring.SideCompetitions, as: Prizes

  @impl true
  def mount(%{"event_id" => event, "round_id" => round}, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(GolfScoring.PubSub, "round:#{round}")

    {:ok,
     socket
     |> assign(
       event: event,
       round: round,
       staff: socket.assigns[:current_staffuser],
       message: nil
     )
     |> refresh()}
  end

  @impl true
  def handle_info({:round_standings_changed, %{round_id: id}}, %{assigns: %{round: id}} = socket),
    do: {:noreply, refresh(socket)}

  def handle_info(_, socket), do: {:noreply, socket}

  @impl true
  def handle_event("refresh", _, socket), do: {:noreply, refresh(assign(socket, :message, nil))}
  def handle_event(_, _, %{assigns: %{report: nil}} = socket), do: {:noreply, refresh(socket)}

  def handle_event(action, params, socket) do
    result = perform(action, params, socket.assigns)
    {:noreply, refresh(assign(socket, :message, feedback(result)))}
  end

  defp refresh(socket) do
    %{staff: actor, event: event, round: round} = socket.assigns

    case Prizes.prizegiving(actor, event, round) do
      {:ok, report} -> assign(socket, :report, report)
      {:error, _} -> assign(socket, report: nil, message: nil)
    end
  end

  defp perform("create", %{"challenge" => form}, a) when is_map(form) do
    Prizes.create_side_competition(a.staff, a.event, a.round, %{
      type: form["type"],
      round_hole_ids: form["holes"],
      competition_category_id: optional(form["category"]),
      prizegiving_required: form["required"] == "true",
      visibility: form["visibility"],
      sponsor_name: form["sponsor"],
      prize: form["prize"],
      instructions: form["instructions"]
    })
  end

  defp perform(action, %{"board_id" => id} = params, a) do
    case Enum.find(a.report.boards, &(&1.id == id)) do
      nil -> {:error, :unknown_board}
      board -> change(action, a.staff, board, a.report.results[id], params)
    end
  end

  defp perform(_, _, _), do: {:error, :invalid}

  defp change("arm", actor, board, _, _), do: Prizes.arm_side_competition(actor, board)
  defp change("open", actor, board, _, _), do: Prizes.open_side_competition(actor, board)
  defp change("cancel", actor, board, _, _), do: Prizes.cancel_side_competition(actor, board)

  defp change("close", actor, board, _, params),
    do:
      Prizes.close_side_competition(actor, board, %{
        challenge_complete: params["complete"] == "true"
      })

  defp change("verify", actor, board, %{state: :draft} = draft, params) do
    # A round broadcast can refresh the socket before a click on the old draft arrives.
    if params["version"] == DateTime.to_iso8601(draft.updated_at),
      do: Prizes.verify_side_competition_result(actor, board, draft),
      else: {:error, :stale_result}
  end

  defp change("finalize", actor, board, _, _),
    do: Prizes.finalize_side_competition_result(actor, board)

  defp change("save", actor, board, result, %{"result" => form}) when is_map(form) do
    attrs = %{
      winner_id: form["winner"],
      runner_up_id: optional(form["runner"]),
      distance_mm: optional(form["distance"]),
      notes: form["notes"]
    }

    cond do
      is_nil(result) ->
        Prizes.record_side_competition_result(actor, board, attrs)

      form["version"] != DateTime.to_iso8601(result.updated_at) ->
        {:error, :stale_result}

      true ->
        Prizes.correct_side_competition_result(
          actor,
          board,
          Map.put(attrs, :expected_updated_at, result.updated_at)
        )
    end
  end

  defp change(_, _, _, _, _), do: {:error, :invalid}

  defp optional(""), do: nil
  defp optional(value), do: value

  defp feedback({:ok, _}), do: "Changes saved."

  defp feedback({:error, :stale_result}),
    do: "The draft changed. Check the latest result against the board."

  defp feedback({:error, :ineligible_entry}),
    do: "Choose distinct eligible players for this challenge."

  defp feedback({:error, _}),
    do: "Changes were not saved. Check the details and current challenge status."

  defp name(:closest_to_pin), do: "Closest to pin"
  defp name(:longest_drive), do: "Longest drive"

  defp lookup(options, id),
    do: Enum.find_value(options, fn {label, key} -> if key == id, do: label end)

  defp title(board, report) do
    targets = Map.get(report.targets, board.id, [])
    holes = for {n, id} <- report.holes, id in targets, do: n

    case holes do
      [] -> name(board.type)
      [hole] -> "#{name(board.type)} on hole #{hole}"
      _ -> "#{name(board.type)} on holes #{Enum.join(holes, ", ")}"
    end
  end

  defp field_class,
    do:
      "block w-full min-w-0 min-h-11 border border-base-content bg-base-100 px-3 py-2 text-base focus-visible:outline-2 focus-visible:outline-offset-2"

  defp action(assigns) do
    ~H"""
    <button
      type={if assigns[:click], do: "button", else: "submit"}
      phx-click={assigns[:click]}
      phx-value-board_id={assigns[:board_id]}
      phx-value-version={assigns[:version]}
      data-confirm={assigns[:confirm]}
      phx-disable-with="Saving…"
      class={[
        "min-h-11 border border-base-content px-4 font-semibold focus-visible:outline-2 focus-visible:outline-offset-2 active:opacity-75 disabled:opacity-60 disabled:cursor-wait",
        if(assigns[:primary],
          do: "bg-base-content text-base-100 hover:opacity-90",
          else: "hover:bg-base-200"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        page_title="Side prizes"
        current_staff_user={@staff}
        event_id={@event}
        round_id={@round}
        current_path={~p"/admin/events/#{@event}/rounds/#{@round}/prizegiving"}
      >
        <:page_actions>
          <.action click="refresh">Refresh</.action>
        </:page_actions>
        <p :if={!@report} role="alert">Prizegiving is unavailable.</p>
        <section
          :if={@report}
          id="prizes"
          aria-labelledby="readiness"
          class="min-w-0 space-y-6 [&_.label]:whitespace-normal [overflow-wrap:anywhere] [&_.label]:text-base-content [&_.label]:text-sm"
        >
          <div class="space-y-2 border-y border-base-300 py-5">
            <h2 id="readiness" class="text-2xl font-semibold" aria-live="polite">
              {if @report.ready?, do: "Ready for prizegiving", else: "Prizegiving on hold"}
            </h2>
            <p :if={@report.ready?}>The round is official and all required prizes are final.</p>
            <.link
              :if={!@report.official?}
              navigate={~p"/admin/events/#{@event}/rounds/#{@round}/finalization"}
              class="inline-flex min-h-11 items-center underline underline-offset-4 focus-visible:outline-2"
            >Review round finalization</.link>
            <ul id="pending-prizes">
              <li
                :for={board <- @report.pending}
                class="flex flex-wrap items-center justify-between gap-x-4 py-2"
              >
                <div>
                  <p class="font-semibold">{board.prize || title(board, @report)}</p>
                  <p class="text-sm">
                    {if board.state == :cancelled,
                      do: "Challenge cancelled, still required",
                      else: "Result pending"}
                  </p>
                </div>
                <a
                  href={"#board-#{board.id}"}
                  aria-label={"View challenge for #{title(board, @report)}"}
                  class="inline-flex min-h-11 items-center underline underline-offset-4 focus-visible:outline-2"
                >View challenge</a>
              </li>
            </ul>
          </div>
          <p :if={@message} role="status">{@message}</p>
          <.setup :if={@report.state in [:draft, :ready]} report={@report} />
          <p :if={@report.boards == []}>No side challenges configured.</p>
          <div class="divide-y divide-base-300">
            <.challenge
              :for={board <- @report.boards}
              board={board}
              report={@report}
              result={@report.results[board.id]}
            />
          </div>
        </section>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp setup(assigns) do
    ~H"""
    <details>
      <summary class="cursor-pointer py-3 font-semibold underline focus-visible:outline-2">
        Add a challenge
      </summary>
      <.form
        for={to_form(%{}, as: :challenge)}
        id="new-challenge"
        phx-submit="create"
        class="max-w-xl space-y-3"
      >
        <.input
          type="select"
          id="type"
          name="challenge[type]"
          label="Challenge"
          value="closest_to_pin"
          options={[{"Closest to pin", "closest_to_pin"}, {"Longest drive", "longest_drive"}]}
          class={field_class()}
        />
        <fieldset>
          <legend>Target holes</legend>
          <div class="flex flex-wrap gap-2">
            <label :for={{n, id} <- @report.holes} class="flex min-h-11 min-w-14 items-center gap-2">
              <input
                type="checkbox"
                name="challenge[holes][]"
                value={id}
                class="size-5 accent-current focus-visible:outline-2"
              />{n}
            </label>
          </div>
        </fieldset>
        <.input
          type="select"
          id="category"
          name="challenge[category]"
          label="Eligibility"
          value=""
          prompt="All players"
          options={@report.categories}
          class={field_class()}
        />
        <.input
          type="select"
          id="visibility"
          name="challenge[visibility]"
          label="Visibility"
          value="organiser_only"
          options={[
            {"Organisers only", "organiser_only"},
            {"Live", "live"},
            {"Reveal after round", "reveal_after_round"}
          ]}
          class={field_class()}
        />
        <.input
          :for={
            {key, label} <- [
              {"sponsor", "Sponsor"},
              {"prize", "Prize"},
              {"instructions", "Instructions"}
            ]
          }
          id={key}
          name={"challenge[#{key}]"}
          value=""
          label={label}
          class={field_class()}
        />
        <.input
          type="checkbox"
          id="required"
          name="challenge[required]"
          value="false"
          label="Required for prizegiving"
          class="size-5 accent-current focus-visible:outline-2"
        />
        <.action primary>Create challenge</.action>
      </.form>
    </details>
    """
  end

  defp challenge(assigns) do
    ~H"""
    <article id={"board-#{@board.id}"} class="space-y-3 py-5">
      <h3 class="text-lg font-semibold">{title(@board, @report)}</h3>
      <p>
        {if @board.prizegiving_required, do: "Required", else: "Optional"} · {String.capitalize(
          to_string(@board.state)
        )}
      </p>
      <p :if={@board.prize} class="font-semibold">{@board.prize}</p>
      <p :if={@board.competition_category_id}>
        {lookup(@report.categories, @board.competition_category_id)}
      </p>
      <p :if={@board.sponsor_name}>Sponsored by {@board.sponsor_name}</p>
      <p :if={@board.instructions}>{@board.instructions}</p>
      <div class="flex flex-wrap gap-3">
        <.action
          :if={@board.state == :draft && @report.state in [:draft, :ready]}
          click="arm"
          board_id={@board.id}
        >
          Arm challenge
        </.action>
        <.action
          :if={@board.state == :armed && @report.state == :scoring_open && @report.admin?}
          click="open"
          board_id={@board.id}
        >
          Open challenge
        </.action>
        <.action
          :if={@board.state in [:draft, :armed, :open]}
          click="cancel"
          board_id={@board.id}
          confirm={
            if @board.prizegiving_required,
              do: "Cancel permanently? This required challenge will still block prizegiving.",
              else: "Cancel this challenge permanently?"
          }
        >
          Cancel challenge
        </.action>
      </div>
      <.form
        :if={@board.state == :open}
        for={to_form(%{})}
        id={"close-#{@board.id}"}
        phx-submit="close"
        class="space-y-3"
      >
        <input type="hidden" name="board_id" value={@board.id} />
        <.input
          :if={@report.state == :scoring_open}
          type="checkbox"
          id={"complete-#{@board.id}"}
          name="complete"
          value="false"
          label="Play has ended for this challenge"
          required
          class="size-5 accent-current focus-visible:outline-2"
        />
        <.action>Close challenge</.action>
      </.form>
      <div :if={@result} class="space-y-1">
        <h4 class="font-semibold">{String.capitalize(to_string(@result.state))} result</h4>
        <p>Winner · {lookup(@report.players, @result.winner_id)}</p>
        <p :if={@result.runner_up_id}>Runner-up · {lookup(@report.players, @result.runner_up_id)}</p>
        <p :if={@result.distance_mm}>{@result.distance_mm} mm</p>
        <p :if={@result.notes}>{@result.notes}</p>
      </div>
      <.action
        :if={@result && @result.state == :draft}
        click="verify"
        version={DateTime.to_iso8601(@result.updated_at)}
        board_id={@board.id}
        confirm="Does this saved result match the physical board?"
      >
        Verify saved result
      </.action>
      <.action
        :if={@result && @result.state == :verified}
        click="finalize"
        board_id={@board.id}
        primary
      >
        Finalize prize
      </.action>
      <details :if={@board.state == :closed && (!@result || @result.state == :draft)} open={!@result}>
        <summary class="cursor-pointer py-3 underline focus-visible:outline-2">
          {if @result, do: "Correct saved result", else: "Record physical board result"}
        </summary>
        <.form
          for={to_form(%{}, as: :result)}
          id={"result-#{@board.id}-#{if @result, do: DateTime.to_unix(@result.updated_at, :microsecond), else: "new"}"}
          phx-submit="save"
          class="max-w-xl space-y-3"
        >
          <input type="hidden" name="board_id" value={@board.id} />
          <input
            :if={@result}
            type="hidden"
            name="result[version]"
            value={DateTime.to_iso8601(@result.updated_at)}
          />
          <.input
            type="select"
            id={"winner-#{@board.id}"}
            name="result[winner]"
            label="Winner"
            value={@result && @result.winner_id}
            options={@report.players}
            prompt="Choose a player"
            required
            class={field_class()}
          />
          <.input
            type="select"
            id={"runner-#{@board.id}"}
            name="result[runner]"
            label="Runner-up (optional)"
            value={@result && @result.runner_up_id}
            options={@report.players}
            prompt="None"
            class={field_class()}
          />
          <.input
            type="number"
            id={"distance-#{@board.id}"}
            name="result[distance]"
            label="Distance in mm (optional)"
            value={@result && @result.distance_mm}
            min="0"
            class={field_class()}
          />
          <.input
            id={"notes-#{@board.id}"}
            name="result[notes]"
            label="Notes (optional)"
            value={@result && @result.notes}
            class={field_class()}
          />
          <.action primary>Save draft</.action>
        </.form>
      </details>
    </article>
    """
  end
end
