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
  def handle_params(params, _, socket) do
    socket = load(socket, params["event_id"])
    course = params["course_id"]

    if Enum.any?(socket.assigns.data.courses || [], fn {_, id} -> id == course end) do
      {:noreply, assign(socket, :course_id, course)}
    else
      {:noreply, socket}
    end
  end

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
          <div class="flex flex-wrap items-center justify-between gap-3">
            <h2 class="text-2xl font-semibold tracking-tight">Your events</h2>
            <button
              :if={@can_create_event}
              class="course-action"
              id="create-event-button"
              phx-click="create_event"
              phx-disable-with="Creating…"
            >
              Create Event
            </button>
            <p :if={!@can_create_event} id="create-event-unavailable" class="text-sm">
              A system administrator can create events.
            </p>
          </div>
          <div
            :if={@last_event_id && @last_event_id == @event_id && @data.rounds == []}
            id="last-created-event"
            data-event-id={@last_event_id}
            class="rounded-xl bg-fairway-soft p-4 text-fairway"
          >
            Event created. Choose an existing course below or
            <.link
              navigate={~p"/admin/events/#{@last_event_id}/course-setup"}
              class="inline-block py-2 font-semibold underline"
            >Open course setup</.link>
          </div>
          <Components.operations data={@data} requested={@requested} course_id={@course_id} />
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
