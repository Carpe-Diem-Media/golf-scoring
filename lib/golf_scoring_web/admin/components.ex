defmodule GolfScoringWeb.Admin.Components do
  @moduledoc false
  use GolfScoringWeb, :html

  attr :data, :map, required: true
  attr :requested, :any, required: true
  attr :course_id, :string, default: nil

  def operations(assigns) do
    ~H"""
    <section id="event-operations" class="space-y-5 [overflow-wrap:anywhere]">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <h2 class="text-sm font-semibold text-fairway">Event operations</h2>
        <button
          id="refresh-operations"
          phx-click="refresh"
          phx-disable-with="Refreshing…"
          class="course-secondary"
        >Refresh</button>
      </div>
      <p :if={@requested && !@data.selected} role="alert">
        Event unavailable. Check your staff assignment.
      </p>
      <p :if={!@requested && @data.events == []}>No events are available to manage.</p>
      <nav
        :if={@data.events != []}
        aria-label="Managed events"
        class="grid gap-2 sm:grid-cols-2 xl:grid-cols-3"
      >
        <div :for={{event, position} <- Enum.with_index(@data.events, 1)} class="min-w-0">
          <.link
            patch={~p"/admin?#{[event_id: event.id]}"}
            aria-current={if event == @data.selected, do: "page"}
            class="block rounded-xl border border-line p-4 hover:bg-fairway-soft aria-[current=page]:border-fairway aria-[current=page]:bg-fairway-soft"
          >
            <span class="block font-semibold">{event.name || "Untitled event #{position}"}</span>
            <span class="text-sm">{event_date(event)} ({Phoenix.Naming.humanize(event.state)})</span>
          </.link>
        </div>
      </nav>
      <p :if={@data.selected && @data.selected.state == :cancelled} id="event-cancelled" role="status">
        Event cancelled. Player access is closed.
      </p>
      <div :if={@data.selected && @data.selected.state != :cancelled} class="space-y-6">
        <div class="course-panel space-y-3">
          <h3 class="text-xl font-semibold">{@data.selected.name || "Event setup"}</h3>
          <p :if={@data.rounds == []}>No rounds have been added to this event.</p>
          <div class="flex flex-wrap gap-x-6">
            <.link
              :if={@data.selected.admin?}
              navigate={~p"/admin/events/#{@data.selected.id}/course-setup"}
              class={link_style()}
            >Course setup</.link>
            <.link navigate={~p"/admin/events/#{@data.selected.id}/messages"} class={link_style()}>Messages</.link>
          </div>
          <p :if={@data.courses == []}>Set up a course before creating a round.</p>
          <.form
            :if={@data.courses not in [nil, []]}
            id="create-round"
            for={%{}}
            phx-submit="create_round"
            class="flex flex-wrap items-end gap-3"
          >
            <input type="hidden" name="event_id" value={@data.selected.id} />
            <div class="min-w-0 grow [&_.label]:text-base-content [&_.fieldset]:mb-0">
              <.input
                type="select"
                id="round-course"
                class="course-control"
                name="course_id"
                label="Course for the new round"
                prompt="Choose a course"
                options={@data.courses}
                value={@course_id}
                required
              />
            </div>
            <button
              type="submit"
              phx-disable-with="Creating…"
              class="course-action"
            >Create round</button>
          </.form>
        </div>
        <.publication
          :if={@data.selected.admin? and @data.selected.state == :draft}
          event={@data.selected}
          rounds={@data.rounds}
        />
        <section
          :if={@data.selected.state == :published}
          class="course-panel space-y-2"
        >
          <% ready? = Enum.any?(@data.rounds, &(&1.state == :ready)) %>
          <p :if={!ready?}>Mark at least one round ready before going live.</p>
          <p :if={ready?}>
            An Event Admin can now mark the event live. Open scoring separately for each ready round.
          </p>
          <button
            :if={@data.selected.admin?}
            id="mark-event-live"
            type="button"
            phx-click="mark_event_live"
            phx-value-event_id={@data.selected.id}
            phx-disable-with="Checking…"
            disabled={!ready?}
            class="course-action"
          >Mark event live</button>
        </section>
        <section
          :if={@data.selected.state == :live and @data.selected.admin?}
          class="course-panel space-y-2"
        >
          <% complete? =
            GolfScoring.Competition.Event.rounds_complete?(Enum.map(@data.rounds, & &1.state)) %>
          <p :if={!complete?}>
            Finalize at least one round and finalize or cancel every other round to complete the event.
          </p>
          <p :if={complete?}>Once you complete the event, you cannot reopen its rounds.</p>
          <button
            id="complete-event"
            type="button"
            phx-click="complete_event"
            phx-value-event_id={@data.selected.id}
            phx-disable-with="Checking…"
            disabled={!complete?}
            class="course-action"
          >Complete event</button>
        </section>
        <.round_summary
          :for={{row, number} <- Enum.with_index(@data.rounds, 1)}
          row={row}
          number={number}
          event={@data.selected.id}
          event_state={@data.selected.state}
        />
        <details
          :if={@data.selected.admin? and @data.selected.state in [:draft, :published, :live]}
          class="course-panel space-y-3"
        >
          <summary class="cursor-pointer py-3 font-medium">Cancel event</summary>
          <p>
            Cancellation stops play and cancels every round, including finalized rounds. Scores are kept, but results lose official status. This cannot be undone.
          </p>
          <button
            id="cancel-event"
            phx-click="cancel_event"
            phx-value-event_id={@data.selected.id}
            data-confirm={"Cancel #{@data.selected.name || "this event"} and all rounds? This cannot be undone."}
            phx-disable-with="Cancelling…"
            class="course-secondary"
          >Cancel entire event</button>
        </details>
      </div>
    </section>
    """
  end

  defp event_date(%{playing_date: nil, created: created}),
    do: "Created " <> Calendar.strftime(created, "%d %b %Y")

  defp event_date(event), do: Calendar.strftime(event.playing_date, "%d %b %Y")

  defp publication(assigns) do
    ~H"""
    <section class="course-panel space-y-3">
      <h3 class="text-lg font-semibold">Publish event</h3>
      <%= if Enum.any?(@rounds, &(&1.state != :cancelled)) do %>
        <p class="text-sm">
          Enter the name and playing date for players. Manage scoring separately for each round.
        </p>
        <.form
          for={%{}}
          id="publish-event"
          phx-submit="publish_event"
          class="flex flex-wrap items-end gap-3 [&_.label]:text-base-content [&_.fieldset]:mb-0"
        >
          <input type="hidden" name="event_id" value={@event.id} />
          <div class="min-w-0 grow">
            <.input
              name="event_name"
              id="event-name"
              label="Event name"
              value={@event.name}
              required
              class="course-control"
            />
          </div>
          <.input
            type="date"
            name="playing_date"
            id="playing-date"
            label="Playing date"
            value={@event.playing_date}
            required
            class="course-control"
          />
          <button
            class="course-action"
            phx-disable-with="Publishing…"
          >Publish event</button>
        </.form>
      <% else %>
        <p id="publication-blocker">
          Add a round with a course before publishing. Cancelled rounds do not count.
        </p>
      <% end %>
    </section>
    """
  end

  defp round_summary(assigns) do
    ~H"""
    <article id={"operations-#{@row.id}"} class="course-panel space-y-3">
      <h3 class="text-lg font-semibold">Round {@number} / {@row.course}</h3>
      <p class="font-medium text-fairway">{Phoenix.Naming.humanize(@row.state)}</p>
      <% counts = @row.counts %>
      <div
        :if={@event_state != :completed && counts && counts.opening}
        class="space-y-2 rounded-xl bg-fairway-soft p-4"
      >
        <div :if={counts.opening != %{}} class="space-y-2">
          <p class="text-sm">
            Before scoring can open, resolve the issues in {opening_areas(counts.opening)}. Then refresh the dashboard.
          </p>
          <%= cond do %>
            <% counts.opening[:setup] -> %>
              <.link
                class="course-action inline-block"
                navigate={~p"/admin/events/#{@event}/rounds/#{@row.id}/setup"}
              >Check round settings</.link>
            <% counts.opening[:registration] -> %>
              <.link
                class="course-action inline-block"
                navigate={~p"/admin/events/#{@event}/rounds/#{@row.id}/registration"}
              >Review starting players</.link>
            <% true -> %>
              <.link
                class="course-action inline-block"
                navigate={~p"/admin/events/#{@event}/rounds/#{@row.id}/groups"}
              >Review groups and roles</.link>
          <% end %>
        </div>
        <p :if={counts.opening == %{} && @row.state == :draft}>
          All checks passed. Mark this round ready to continue.
        </p>
        <p :if={@row.state == :ready and @event_state != :live} class="text-sm">
          Scoring stays closed until the event is live.
        </p>
        <p :if={@row.state == :ready and @event_state == :live} class="text-sm">
          Opening scoring locks both scoring tracks and lets scorers submit scores.
        </p>
        <button
          id={if @row.state == :draft, do: "mark-ready-#{@row.id}", else: "open-scoring-#{@row.id}"}
          type="button"
          phx-click={if @row.state == :draft, do: "mark_ready", else: "open_scoring"}
          phx-value-round_id={@row.id}
          phx-disable-with="Checking…"
          aria-label={
            if @row.state == :draft,
              do: "Mark ready for round #{@number}",
              else: "Open scoring for round #{@number}"
          }
          disabled={counts.opening != %{} or (@row.state == :ready and @event_state != :live)}
          class="course-action"
        >
          {if @row.state == :draft, do: "Mark ready", else: "Open scoring"}
        </button>
      </div>
      <dl :if={counts} class="divide-y divide-line border-y border-line tabular-nums">
        <.area
          :if={counts.opening}
          label="Round setup"
          path={~p"/admin/events/#{@event}/rounds/#{@row.id}/setup"}
        >
          <span :if={counts.opening[:setup]}>Setup blockers ({counts.opening[:setup]})</span>
          <span :if={!counts.opening[:setup]}>Round settings complete</span>
          <p :if={counts.opening[:setup]}>Check the route, tees, handicaps and scoring tracks.</p>
        </.area>
        <.area label="Registration" path={~p"/admin/events/#{@event}/rounds/#{@row.id}/registration"}>
          <%= if counts.registration == %{} do %>
            No players registered yet.
          <% else %>
            {counts.registration[:checked_in] || 0} checked in, {counts.registration[:expected] || 0} awaiting check-in<span :if={
              counts.registration[:no_show]
            }>, {counts.registration.no_show} no-shows</span><span :if={
              counts.registration[:withdrawn_before_start]
            }>, {counts.registration.withdrawn_before_start} withdrawn</span><span :if={
              counts.registration[:replaced_before_start]
            }>, {counts.registration.replaced_before_start} replaced</span>
          <% end %>
          <p :if={counts.opening && counts.opening[:registration]}>
            Registration blockers ({counts.opening.registration}). Check the starting players.
          </p>
        </.area>
        <.area
          :if={counts.opening}
          label="Groups and roles"
          path={~p"/admin/events/#{@event}/rounds/#{@row.id}/groups"}
        >
          <span :if={counts.opening[:groups]}>Group and side blockers ({counts.opening[:groups]})</span>
          <span :if={!counts.opening[:groups]}>Groups and roles complete</span>
          <p :if={counts.opening[:groups]}>
            Check group starts, partnerships, scorers and verifiers.
          </p>
        </.area>
        <.area
          label="Scoring support"
          path={~p"/admin/events/#{@event}/rounds/#{@row.id}/group-support"}
        >
          <p :if={counts.attention > 0} class="font-semibold">
            Groups needing attention ({counts.attention})
          </p>
          <%= if counts.standings_unavailable do %>
            Score counts unavailable. Check round setup and standings.
          <% else %>
            {counts.missing} missing scores, {counts.verification} awaiting verification
          <% end %>
        </.area>
        <.area
          label="Score queries"
          path={~p"/admin/events/#{@event}/rounds/#{@row.id}/score-queries"}
        >
          {counts.queries} unresolved
        </.area>
        <.area label="Finalization" path={~p"/admin/events/#{@event}/rounds/#{@row.id}/finalization"}>
          Blockers in total ({counts.finalization})
        </.area>
        <.area label="Prizegiving" path={~p"/admin/events/#{@event}/rounds/#{@row.id}/prizegiving"}>
          Required prizes pending ({counts.prizes.pending}). {if counts.prizes.official?,
            do: "Results official.",
            else: "Waiting for official results."}
        </.area>
      </dl>
    </article>
    """
  end

  defp opening_areas(counts) do
    [registration: "Registration", setup: "Round setup", groups: "Groups and roles"]
    |> Enum.filter(fn {area, _} -> Map.has_key?(counts, area) end)
    |> Enum.map_join(", ", &elem(&1, 1))
  end

  defp area(assigns) do
    ~H"""
    <div class="grid items-baseline gap-x-5 py-2 sm:grid-cols-[12rem_1fr]">
      <dt><.link navigate={@path} class={link_style()}>{@label}</.link></dt>
      <dd class="pb-2 sm:pb-0">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  defp link_style,
    do:
      "inline-block py-3 text-fairway font-semibold underline underline-offset-4 hover:decoration-2 focus-visible:outline-2"
end
