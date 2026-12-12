defmodule GolfScoringWeb.Admin.SponsorsLive do
  @moduledoc false
  use GolfScoringWeb, :live_view
  alias GolfScoring.Sponsorship
  alias GolfScoring.Sponsorship.Content

  @impl true
  def mount(%{"event_id" => event}, _session, socket) do
    {:ok,
     socket
     |> assign(event_id: event, staff: socket.assigns.current_staffuser, notice: nil)
     |> reload()}
  end

  defp reload(socket) do
    case Sponsorship.management_view(socket.assigns.staff, socket.assigns.event_id) do
      {:ok, data} -> assign(socket, data: data, targets: targets(data))
      {:error, _} -> assign(socket, data: nil, targets: [], notice: nil)
    end
  end

  defp targets(data) do
    holes =
      for h <- data.holes do
        {"Round #{short(h.round_id)} / Hole #{h.number} (play order #{h.order})", "hole:#{h.id}"}
      end

    competitions =
      for c <- data.competitions do
        type = Phoenix.Naming.humanize(c.type)

        label =
          ["Round #{short(c.round_id)}", type, c.holes && "Hole(s) #{c.holes}", c.prize]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(" / ")

        {"#{label} (#{short(c.id)})", "side:#{c.id}"}
      end

    [{"Event", "event"} | holes ++ competitions]
  end

  defp short(id), do: String.slice(id, 0, 8)

  defp target("event"), do: :event
  defp target("hole:" <> id), do: {:round_hole, id}
  defp target("side:" <> id), do: {:side_competition, id}
  defp target(_), do: :invalid

  defp placement_label(options, placement) do
    Enum.find_value(options, fn {label, key} ->
      if target(key) == placement_target(placement), do: label
    end)
  end

  defp placement_target(%{scope: :event}), do: :event
  defp placement_target(%{scope: :round_hole, round_hole_id: id}), do: {:round_hole, id}

  defp placement_target(%{scope: :side_competition, side_competition_id: id}),
    do: {:side_competition, id}

  @impl true
  def handle_event(action, params, socket) do
    %{staff: actor, event_id: event} = socket.assigns
    result = perform(action, params, actor, event)
    {:noreply, socket |> assign(:notice, feedback(result)) |> reload()}
  end

  defp perform("create", %{"sponsor" => attrs}, actor, event) when is_map(attrs),
    do: Sponsorship.create_sponsor(actor, event, fields(attrs))

  defp perform("edit", %{"sponsor_id" => id, "sponsor" => attrs}, actor, event)
       when is_map(attrs),
       do: Sponsorship.update_sponsor(actor, event, id, fields(attrs))

  defp perform("place", %{"sponsor_id" => id, "target" => key}, actor, event),
    do: Sponsorship.create_sponsor_placement(actor, event, id, target(key))

  defp perform("publish", %{"id" => id}, actor, event),
    do: Sponsorship.publish_sponsor_placement(actor, event, id)

  defp perform("archive_placement", %{"id" => id}, actor, event),
    do: Sponsorship.archive_sponsor_placement(actor, event, id)

  defp perform("archive_sponsor", %{"id" => id}, actor, event),
    do: Sponsorship.archive_sponsor(actor, event, id)

  defp perform(_, _, _, _), do: {:error, :invalid_input}

  defp fields(attrs) do
    for key <- [:name, :description, :destination_url, :media_url],
        value = Map.get(attrs, Atom.to_string(key)),
        is_binary(value),
        into: %{} do
      {key, if(String.trim(value) != "", do: String.trim(value))}
    end
  end

  defp feedback({:ok, _}), do: "Changes saved."

  defp feedback({:error, {:invalid_url, _}}),
    do: "Use a valid HTTPS address without login details."

  defp feedback({:error, _}), do: "Changes were not saved. Check the details and placement."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        page_title="Sponsors"
        current_staff_user={@staff}
        current_path={~p"/admin/events/#{@event_id}/sponsors"}
        event_id={@event_id}
      >
        <p :if={!@data} id="sponsors-unavailable" role="alert">
          Sponsor management is unavailable for this event.
        </p>
        <section
          :if={@data}
          id="sponsors"
          class="max-w-3xl space-y-5 [overflow-wrap:anywhere] [&_.label]:text-base-content"
        >
          <p :if={@notice} role="status">{@notice}</p>
          <details class="border-b border-base-300 pb-3" open={@data.sponsors == []}>
            <summary class="min-h-11 cursor-pointer py-2 font-semibold focus-visible:outline-2">
              Add sponsor
            </summary>
            <.editor id="new-sponsor" sponsor={nil} />
          </details>
          <p :if={@data.sponsors == []} id="sponsors-empty">No sponsors yet.</p>
          <article
            :for={s <- @data.sponsors}
            id={"sponsor-#{s.id}"}
            class="space-y-3 border-b border-base-300 pb-5"
          >
            <h2 class="text-xl font-semibold">{s.name}</h2>
            <p :if={s.state == :archived}>Archived. All placements are hidden.</p>
            <div :if={s.state == :active} class="space-y-3">
              <.preview content={Content.display(s)} />
              <details>
                <summary class="min-h-11 cursor-pointer py-2 underline underline-offset-4 focus-visible:outline-2">
                  Edit sponsor
                </summary>
                <.editor id={"edit-#{s.id}"} sponsor={s} />
                <button
                  type="button"
                  phx-click="archive_sponsor"
                  phx-value-id={s.id}
                  data-confirm="Archive this sponsor and hide all placements?"
                  class={button_class()}
                >Archive sponsor</button>
              </details>
              <form id={"place-#{s.id}"} phx-submit="place" class="flex flex-wrap items-end gap-x-3">
                <input type="hidden" name="sponsor_id" value={s.id} />
                <div class="min-w-0 flex-auto">
                  <.input
                    name="target"
                    id={"target-#{s.id}"}
                    label="Placement"
                    type="select"
                    options={@targets}
                    value="event"
                    class={field_class()}
                  />
                </div>
                <button class={[button_class(), "mb-2"]}>Add draft</button>
              </form>
              <ul class="divide-y divide-base-300">
                <li
                  :for={p <- Map.get(@data.placements, s.id, [])}
                  id={"placement-#{p.id}"}
                  class="flex flex-wrap items-center gap-3 py-3"
                >
                  <span class="basis-full font-medium sm:flex-1 sm:min-w-48">{placement_label(
                    @targets,
                    p
                  )}</span>
                  <span class="mr-auto">{Phoenix.Naming.humanize(p.state)}</span>
                  <button
                    :if={p.state == :draft}
                    phx-click="publish"
                    phx-value-id={p.id}
                    class={button_class()}
                  >Publish</button>
                  <button
                    :if={p.state != :archived}
                    phx-click="archive_placement"
                    data-confirm="Archive this placement?"
                    phx-value-id={p.id}
                    class={button_class()}
                  >Archive</button>
                </li>
              </ul>
            </div>
          </article>
        </section>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp editor(assigns) do
    ~H"""
    <form id={@id} phx-submit={if @sponsor, do: "edit", else: "create"} class="mb-3">
      <input :if={@sponsor} type="hidden" name="sponsor_id" value={@sponsor.id} />
      <.input
        :for={
          {key, label, type} <- [
            {:name, "Sponsor name", "text"},
            {:description, "Description", "textarea"},
            {:destination_url, "Website (HTTPS)", "url"},
            {:media_url, "Image (HTTPS)", "url"}
          ]
        }
        id={"#{@id}-#{key}"}
        name={"sponsor[#{key}]"}
        label={label}
        type={type}
        required={key == :name}
        value={@sponsor && Map.fetch!(@sponsor, key)}
        class={field_class()}
      />
      <button class={button_class()}>{if @sponsor, do: "Save changes", else: "Create sponsor"}</button>
    </form>
    """
  end

  defp preview(assigns) do
    ~H"""
    <p :if={@content.description}>{@content.description}</p>
    <div :if={@content.link || @content.image} class="flex flex-wrap gap-x-5">
      <a
        :if={@content.link}
        href={@content.link.href}
        rel={@content.link.rel}
        referrerpolicy={@content.link.referrerpolicy}
        class="inline-flex min-h-11 items-center underline underline-offset-4 focus-visible:outline-2"
      >Visit website</a>
      <a
        :if={@content.image}
        href={@content.image.src}
        target="_blank"
        rel="noreferrer noopener"
        referrerpolicy={@content.image.referrerpolicy}
        class="inline-flex min-h-11 items-center underline underline-offset-4 focus-visible:outline-2"
      >Open image in new tab</a>
    </div>
    """
  end

  defp field_class,
    do:
      "block min-h-11 w-full border border-base-content bg-base-100 px-3 py-2 text-base focus-visible:outline-2 focus-visible:outline-offset-2"

  defp button_class,
    do:
      "min-h-11 border border-base-content px-4 py-2 text-sm font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait focus-visible:outline-2 focus-visible:outline-offset-2"
end
