defmodule GolfScoringWeb.Admin.MessagesLive do
  use GolfScoringWeb, :live_view
  alias GolfScoring.Communications
  alias GolfScoring.Communications.MessageMonitor

  @impl true
  def mount(%{"event_id" => event} = params, _, socket) do
    {:ok,
     socket
     |> assign(
       staff: socket.assigns.current_staffuser,
       event: event,
       round: params["round_id"],
       path: ~p"/admin/events/#{event}/messages",
       notice: nil,
       draft: %{},
       sending: nil
     )
     |> refresh()}
  end

  defp refresh(socket) do
    a = socket.assigns
    data = MessageMonitor.load(a.staff, a.event, a.round)

    if data do
      assign(socket,
        data: data,
        round: data.round,
        audiences: audiences(data),
        triggers: triggers(data)
      )
    else
      assign(socket, data: nil, draft: %{}, sending: nil, audiences: [], triggers: [])
    end
  end

  defp audiences(data) do
    [
      {"All event players", "all_event_players", :all_event_players, nil},
      {"Organisers (Event Admins and Competition Managers)", "organisers", :organisers, nil}
    ] ++
      for {type, id, names} <- data.targets do
        {"#{Phoenix.Naming.humanize(type)} (#{names})", "#{type}:#{id}", type, id}
      end
  end

  defp triggers(data) do
    basic = [
      {"Manual", "manual", :manual, %{}},
      {"Scheduled time", "scheduled_time", :scheduled_time, %{}}
    ]

    if data.round do
      holes =
        for {number, id} <- data.holes,
            type <- [:hole_completed, :next_hole_ready],
            do:
              {"#{Phoenix.Naming.humanize(type)} (hole #{number})", "#{type}:#{id}", type,
               %{round_hole_id: id}}

      counts =
        for {type, range} <- [holes_completed: 1..18, holes_remaining: 0..17],
            n <- range,
            do: {"#{Phoenix.Naming.humanize(type)} (#{n})", "#{type}:#{n}", type, %{milestone: n}}

      basic ++
        [
          {"Round started", "round_started", :round_started, %{}},
          {"Round completed", "round_completed", :round_completed, %{}}
        ] ++ counts ++ holes
    else
      basic
    end
  end

  defp options(list), do: Enum.map(list, fn {label, key, _, _} -> {label, key} end)
  defp choice(list, key), do: Enum.find(list, &(elem(&1, 1) == key))

  @impl true
  def handle_event("create", %{"message" => params}, socket) when is_map(params) do
    a = socket.assigns

    result =
      with {_, _, audience, id} <- choice(a.audiences, params["audience"]),
           {_, _, trigger, extra} <- choice(a.triggers, params["trigger"]),
           body when is_binary(body) <- params["body"],
           ack when ack in ["none", "optional", "required"] <- params["acknowledgement"] do
        attrs =
          Map.merge(extra, %{
            audience: audience,
            audience_id: id,
            trigger: trigger,
            channels: [:in_app],
            body: body,
            acknowledgement: if(audience == :organisers, do: :none, else: ack),
            round_id: a.round
          })

        Communications.create_event_message(a.staff, a.event, attrs)
      else
        _ -> {:error, :invalid}
      end

    case result do
      {:ok, _} ->
        finish(assign(socket, :draft, %{}), result, "Draft saved.")

      _ ->
        finish(
          assign(
            socket,
            :draft,
            Map.filter(Map.take(params, ~w(body audience trigger acknowledgement)), fn {_, v} ->
              is_binary(v)
            end)
          ),
          result,
          nil
        )
    end
  end

  def handle_event(
        action,
        %{"message_id" => id} = params,
        %{assigns: %{data: %{messages: messages}}} = socket
      ) do
    case Enum.find(messages, &(&1.id == id)) do
      nil -> finish(socket, {:error, :invalid}, nil)
      message -> change(socket, message, action, params)
    end
  end

  def handle_event(_, _, socket),
    do: {:noreply, socket |> assign(notice: nil, sending: nil) |> refresh()}

  defp change(socket, %{trigger: :manual, state: :armed} = message, "prepare", _) do
    {:noreply,
     socket
     |> assign(sending: %{id: message.id, key: Ecto.UUID.generate()}, notice: nil)
     |> refresh()}
  end

  defp change(socket, m, action, params) do
    a = socket.assigns

    result =
      case action do
        "arm" -> Communications.arm_event_message(a.staff, m)
        "cancel" -> Communications.cancel_event_message(a.staff, m)
        "close" -> Communications.close_event_message(a.staff, m)
        "schedule" -> schedule(a.staff, m, params["time"])
        "send" -> dispatch(a, m, params["key"])
        _ -> {:error, :invalid}
      end

    finish(
      socket,
      result,
      if(action == "send", do: "Dispatch recorded.", else: "Message updated.")
    )
  end

  defp schedule(actor, message, time) when is_binary(time) do
    case DateTime.from_iso8601(time <> ":00Z") do
      {:ok, at, _} -> Communications.schedule_event_message(actor, message, at)
      _ -> {:error, :invalid_transition}
    end
  end

  defp schedule(_, _, _), do: {:error, :invalid_transition}

  defp dispatch(%{staff: actor, sending: %{id: id, key: key}}, %{id: id} = message, key),
    do: Communications.trigger_manual_dispatch(actor, message, key)

  defp dispatch(_, _, _), do: {:error, :invalid}

  defp finish(socket, result, success) do
    notice =
      case result do
        {:ok, _} ->
          success

        {:error, :empty_audience} ->
          "No eligible recipients. No dispatch was created."

        {:error, :invalid_transition} ->
          "Check the message state and choose a future time for schedules."

        _ ->
          "No change made. Check the audience, trigger and plain text. Angle brackets are not allowed."
      end

    {:noreply, socket |> assign(notice: notice, sending: nil) |> refresh()}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        current_staff_user={@staff}
        event_id={@event}
        current_path={@path}
        page_title="Event messages"
      >
        <p :if={!@data} role="alert">Messages are unavailable.</p>
        <div
          :if={@data}
          id="message-monitor"
          class="max-w-3xl space-y-6 [overflow-wrap:anywhere] [&_.label]:text-base-content"
        >
          <p :if={@notice} role="status">{@notice}</p>
          <section
            :if={@data.notices != []}
            id="organiser-notices"
            class="space-y-3 border-b border-base-300 pb-4"
          >
            <h2 class="text-xl font-semibold">Notices for you</h2>
            <p :for={{time, body} <- @data.notices}>
              <time class="block text-sm">{stamp(time)}</time>{body}
            </p>
          </section>
          <section class="max-w-xl space-y-4">
            <h2 class="text-xl font-semibold">New in-app message</h2>
            <nav
              :if={length(@data.rounds) > 1}
              class="flex flex-wrap gap-4"
              aria-label="Authoring round"
            >
              <.link
                :for={r <- @data.rounds}
                navigate={~p"/admin/events/#{@event}/messages?round_id=#{r}"}
                class="underline"
                aria-current={if r == @round, do: "page"}
              >Round {String.slice(r, 0, 8)}</.link>
            </nav>
            <p :if={@round}>Round {String.slice(@round, 0, 8)}</p>
            <p>
              Progress messages reach each group at its own milestone. Organiser notices go to active event admins and competition managers.
            </p>
            <form id="message-form" phx-submit="create" class="space-y-3">
              <.input
                name="message[body]"
                id="message-body"
                label="Message (plain text)"
                type="textarea"
                rows="3"
                required
                value={@draft["body"]}
                class={field()}
              />
              <.input
                name="message[audience]"
                id="message-audience"
                label="Audience"
                type="select"
                required
                prompt="Choose recipients"
                options={options(@audiences)}
                value={@draft["audience"]}
                class={field()}
              />
              <.input
                name="message[trigger]"
                id="message-trigger"
                label="Trigger"
                type="select"
                required
                prompt="Choose when to send"
                options={options(@triggers)}
                value={@draft["trigger"]}
                class={field()}
              />
              <.input
                name="message[acknowledgement]"
                id="message-ack"
                label="Player acknowledgement"
                type="select"
                options={[{"None", "none"}, {"Optional", "optional"}, {"Required", "required"}]}
                value={@draft["acknowledgement"] || "none"}
                class={field()}
              />
              <button class={control()} phx-disable-with="Saving…">Save draft</button>
            </form>
          </section>
          <section id="messages" class="space-y-4 border-t border-base-300 pt-5">
            <div class="flex flex-wrap items-center justify-between gap-3">
              <h2 class="text-xl font-semibold">Dispatch monitor</h2>
              <button phx-click="refresh" class={control()}>Refresh status</button>
            </div>
            <p :if={@data.messages == []}>No messages yet.</p>
            <article
              :for={m <- @data.messages}
              id={"message-#{m.id}"}
              class="space-y-3 border-t border-base-300 py-5"
            >
              <h3 class="font-semibold whitespace-pre-wrap">{m.body}</h3>
              <p>
                {Phoenix.Naming.humanize(m.state)} · {Phoenix.Naming.humanize(m.trigger)} {m.milestone}
                <span :if={m.round_hole_id}>Hole {Map.get(@data.numbers, m.round_hole_id)}</span>
              </p>
              <p>Channels: {Enum.map_join(m.channels, ", ", &channel/1)}</p>
              <p :if={m.acknowledgement != :none}>Player acknowledgement: {m.acknowledgement}</p>
              <p>Audience: {audience_label(m, @audiences)}</p>
              <p :if={m.round_id}>Round {String.slice(m.round_id, 0, 8)}</p>
              <p :if={m.scheduled_at}>Scheduled for {stamp(m.scheduled_at)}</p>
              <div class="flex flex-wrap items-end gap-3">
                <button
                  :if={m.state == :draft and m.trigger != :scheduled_time}
                  phx-click="arm"
                  phx-value-message_id={m.id}
                  class={control()}
                >Arm message</button>
                <form
                  :if={m.state == :draft and m.trigger == :scheduled_time}
                  phx-submit="schedule"
                  class="space-y-2"
                >
                  <input type="hidden" name="message_id" value={m.id} />
                  <.input
                    type="datetime-local"
                    name="time"
                    id={"time-#{m.id}"}
                    value=""
                    label="Send at (UTC)"
                    required
                    class={field()}
                  />
                  <button class={control()}>Schedule</button>
                </form>
                <button
                  :if={m.state == :armed and m.trigger == :manual}
                  phx-click="prepare"
                  phx-value-message_id={m.id}
                  class={control()}
                >Send now</button>
                <button
                  :if={m.state in [:armed, :scheduled]}
                  phx-click="close"
                  phx-value-message_id={m.id}
                  class={control()}
                >Close</button>
                <button
                  :if={m.state in [:armed, :scheduled, :draft]}
                  phx-click="cancel"
                  phx-value-message_id={m.id}
                  class={control()}
                >Cancel message</button>
              </div>
              <form
                :if={@sending && @sending.id == m.id && m.state == :armed}
                phx-submit="send"
                id="confirm-send"
                class="space-y-2"
              >
                <input type="hidden" name="message_id" value={m.id} />
                <input type="hidden" name="key" value={@sending.key} />
                <p>Send to {audience_label(m, @audiences)} now?</p>
                <button class={control()} phx-disable-with="Sending…">Confirm send</button>
                <button type="button" phx-click="dismiss" class={control()}>Go back</button>
              </form>
              <div :if={!Map.has_key?(@data.history, m.id)}>
                <%= if blocked_at = @data.blocked[m.id] do %>
                  <p class="font-semibold">No eligible recipients at {stamp(blocked_at)}.</p>
                  <p>
                    The worker checks every 15 seconds and may send later. Cancel the message to stop retries.
                  </p>
                <% else %>
                  <p>No dispatches yet.</p>
                <% end %>
              </div>
              <details
                :for={row <- Map.get(@data.history, m.id, [])}
                id={"dispatch-#{row.dispatch.id}"}
              >
                <summary class="cursor-pointer py-3 font-semibold focus-visible:outline-2">
                  {stamp(row.dispatch.inserted_at)} · {Phoenix.Naming.humanize(row.dispatch.state)}
                </summary>
                <p>Trigger identity: {row.dispatch.trigger_identity}</p>
                <ul>
                  <li :for={d <- row.deliveries} class="py-2">
                    {channel(d.channel)} · {d.count} {d.state}<span :if={d.channel != :in_app}>, attempts: {d.attempts}</span>
                    <span :if={d.next}>Next attempt: {stamp(d.next)}</span>
                  </li>
                </ul>
              </details>
            </article>
          </section>
        </div>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp audience_label(m, options) do
    case Enum.find(options, fn {_, _, type, id} -> type == m.audience and id == m.audience_id end) do
      {label, _, _, _} -> label
      nil -> "#{Phoenix.Naming.humanize(m.audience)} #{m.audience_id}"
    end
  end

  defp channel(:in_app), do: "In-app"
  defp channel(:email), do: "Email"
  defp channel(:whatsapp), do: "WhatsApp"

  defp stamp(at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M:%S UTC")

  defp field,
    do:
      "block w-full min-h-11 rounded border border-current bg-base-100 px-3 py-2 focus-visible:outline-2"

  defp control,
    do:
      "min-h-11 cursor-pointer rounded border border-current px-4 py-2 font-semibold hover:bg-base-200 focus-visible:outline-2"
end
