defmodule GolfScoringWeb.Admin.DashboardLive do
  @moduledoc false

  use GolfScoringWeb, :live_view

  alias GolfScoring.Accounts.StaffUser
  alias GolfScoring.Competition
  alias GolfScoring.Competition.Event
  alias GolfScoring.Competition.Services.CreateEvent
  alias GolfScoring.Competition.Services.EventOperations
  alias GolfScoring.Repo
  alias GolfScoringWeb.Admin.Components

  @impl true
  def mount(_params, _session, socket) do
    case socket.assigns[:current_staffuser] do
      %StaffUser{status: :active} = staff ->
        fresh = Repo.get!(StaffUser, staff.id)

        {:ok,
         socket
         |> assign(:current_staff_user, fresh)
         |> assign(:page_title, "Admin dashboard")
         |> assign(:current_path, ~p"/admin")
         |> assign(:event_id, nil)
         |> assign(:can_create_event, can_create_event?(fresh))
         |> assign(:last_event_id, nil)}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/admin/sign-in")}
    end
  end

  @impl true
  def handle_params(params, _, socket), do: {:noreply, load(socket, params["event_id"])}

  defp load(socket, requested) do
    data = EventOperations.load(socket.assigns.current_staff_user, requested)

    assign(socket,
      data: data,
      course_id: nil,
      opening_notice: nil,
      requested: requested,
      event_id: if(data.selected && data.selected.admin?, do: data.selected.id)
    )
  end

  @impl true
  def handle_event("refresh", _, socket), do: {:noreply, load(socket, socket.assigns.requested)}

  def handle_event(action, params, socket) when action in ["mark_ready", "open_scoring"] do
    %{data: data, current_staff_user: staff} = socket.assigns
    round_id = params["round_id"]

    result =
      case Enum.find(data.rounds, &(&1.id == round_id)) do
        %{state: :draft} when action == "mark_ready" ->
          Competition.mark_round_ready(staff, data.selected.id, round_id)

        %{state: :ready} when action == "open_scoring" ->
          Competition.open_round(staff, data.selected.id, round_id)

        _ ->
          {:error, :unavailable}
      end

    {:noreply,
     socket
     |> load(if(data.selected, do: data.selected.id, else: socket.assigns.requested))
     |> assign(:opening_notice, opening_notice(result))}
  end

  def handle_event("mark_event_live", params, socket) do
    %{event_id: id, current_staff_user: staff, requested: requested} = socket.assigns

    with true <- is_binary(id) and params["event_id"] == id,
         %Event{state: :published} = event <- Repo.get(Event, id),
         {:ok, _} <- Competition.mark_event_live(event, actor: staff) do
      {:noreply, socket |> load(id) |> put_flash(:info, "Event live. Scoring is still closed.")}
    else
      _ ->
        {:noreply,
         socket
         |> load(requested || id)
         |> put_flash(
           :error,
           "Could not go live. Check your access and the event and round status."
         )}
    end
  end

  def handle_event("cancel_event", params, socket) do
    %{event_id: id, current_staff_user: staff, data: data} = socket.assigns

    with true <- is_binary(id) and params["event_id"] == id,
         %Event{} = event <- Repo.get(Event, id),
         true <- event.state == data.selected.state,
         {:ok, _} <- Competition.cancel_event(event, actor: staff) do
      {:noreply, push_patch(socket, to: ~p"/admin?#{[event_id: id]}")}
    else
      _ ->
        {:noreply,
         socket
         |> load(socket.assigns.requested || id)
         |> put_flash(
           :error,
           "Could not cancel the event. Check your access and the current event status."
         )}
    end
  end

  def handle_event("complete_event", params, socket) do
    %{event_id: id, current_staff_user: staff, requested: requested} = socket.assigns

    with true <- is_binary(id) and params["event_id"] == id,
         %Event{state: :live} = event <- Repo.get(Event, id),
         {:ok, _} <- Competition.complete_event(event, actor: staff) do
      {:noreply, socket |> load(id) |> put_flash(:info, "Event completed.")}
    else
      _ ->
        {:noreply,
         socket
         |> load(requested || id)
         |> put_flash(
           :error,
           "Could not complete the event. Check your access and the current round results."
         )}
    end
  end

  def handle_event("publish_event", params, socket) do
    %{event_id: event_id, current_staff_user: staff, requested: requested} = socket.assigns

    with true <- is_binary(event_id) and params["event_id"] == event_id,
         %Event{state: :draft} = event <- Repo.get(Event, event_id),
         {:ok, _} <-
           Competition.publish_event(event, Map.take(params, ["event_name", "playing_date"]),
             actor: staff
           ) do
      {:noreply, socket |> load(event_id) |> put_flash(:info, "Event published.")}
    else
      _ ->
        {:noreply,
         socket
         |> load(requested || event_id)
         |> put_flash(
           :error,
           "Could not publish. Check the event name, playing date, rounds and your access."
         )}
    end
  end

  def handle_event("create_round", params, socket) do
    %{event_id: event_id, current_staff_user: staff, data: data} = socket.assigns
    course_id = if is_binary(params["course_id"]), do: params["course_id"]

    with true <- is_binary(event_id) and params["event_id"] == event_id,
         true <- List.keymember?(data.courses || [], course_id, 1),
         {:ok, round} <- Competition.create_round(event_id, course_id, actor: staff) do
      {:noreply,
       push_navigate(socket, to: ~p"/admin/events/#{event_id}/rounds/#{round.id}/setup")}
    else
      _ ->
        {:noreply,
         socket
         |> load(socket.assigns.requested || event_id)
         |> assign(:course_id, course_id)
         |> put_flash(
           :error,
           "Could not create the round. Check your event access and course selection."
         )}
    end
  end

  def handle_event("create_event", _params, socket) do
    staff = Repo.get!(StaffUser, socket.assigns.current_staff_user.id)

    case CreateEvent.create(staff, %{"source" => "admin_dashboard"}) do
      {:ok, %{event: event}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Event created.")
         |> assign(:last_event_id, event.id)
         |> load(event.id)}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You are not allowed to create Events.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Event creation failed.")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @current_staff_user}}>
      <AppShell.staff
        flash={@flash}
        page_title={@page_title}
        current_staff_user={@current_staff_user}
        current_path={@current_path}
        event_id={@event_id}
        breadcrumbs={[%{label: "Dashboard"}]}
      >
        <section id="admin-dashboard" class="space-y-6">
          <p :if={@opening_notice} role="status" id="opening-notice">{@opening_notice}</p>
          <Components.operations data={@data} requested={@requested} course_id={@course_id} />
          <div class="max-w-3xl border-t border-base-300 pt-6">
            <h2 class="text-lg font-semibold">Event creation</h2>
            <p class="mt-2 text-sm text-base-content/70">
              Create a draft Event with an initial Event Admin assignment.
            </p>

            <div class="mt-4 flex flex-wrap items-center gap-3">
              <%= if @can_create_event do %>
                <button
                  class="min-h-11 rounded border border-current px-4 font-semibold hover:bg-base-200 focus-visible:outline-2"
                  id="create-event-button"
                  phx-click="create_event"
                >
                  Create Event
                </button>
              <% else %>
                <p id="create-event-unavailable" class="text-sm text-base-content/70">
                  Event creation requires an active SYSTEM_ADMIN account.
                </p>
              <% end %>
            </div>

            <%= if @last_event_id && @last_event_id == @event_id do %>
              <div id="last-created-event" data-event-id={@last_event_id} class="mt-4 space-y-2">
                <p class="text-sm text-success">Event created.</p>
                <.link
                  navigate={~p"/admin/events/#{@last_event_id}/course-setup"}
                  class="inline-block py-3 underline focus-visible:outline-2"
                >
                  Open course setup
                </.link>
              </div>
            <% end %>
          </div>
        </section>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp opening_notice({:ok, %{round: %{state: :ready}}}),
    do: "Round ready. Scoring is still closed."

  defp opening_notice({:ok, %{round: %{state: :scoring_open}}}), do: "Scoring is open."

  defp opening_notice({:error, {:round_opening_blocked, _, _}}),
    do: "The round has blockers. Review the updated checks below."

  defp opening_notice(_), do: "No change made. Check your access and the current round status."

  defp can_create_event?(%StaffUser{status: :active, system_admin: true}), do: true
  defp can_create_event?(_), do: false
end
