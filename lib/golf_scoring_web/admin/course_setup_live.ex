defmodule GolfScoringWeb.Admin.CourseSetupLive do
  @moduledoc false

  use GolfScoringWeb, :live_view

  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.StaffUser
  alias GolfScoring.GolfCatalog
  alias GolfScoring.GolfCatalog.Services.CreateStandardCourse
  alias GolfScoring.GolfCatalog.Services.SaveScorecard
  alias GolfScoring.Repo
  alias GolfScoringWeb.Admin.InputParsing

  alias GolfScoringWeb.Admin.TeeScorecard

  @impl true
  def mount(%{"event_id" => event_id}, _session, socket) do
    with %StaffUser{status: :active} = staff <- socket.assigns[:current_staffuser],
         {:ok, event_uuid} <- Ecto.UUID.cast(event_id),
         true <- ActiveEventRole.authorized?(staff.id, event_uuid, :event_admin) do
      fresh = Repo.get!(StaffUser, staff.id)

      {:ok,
       socket
       |> assign(:current_staff_user, fresh)
       |> assign(:page_title, "Course setup")
       |> assign(:current_path, ~p"/admin/events/#{event_uuid}/course-setup")
       |> assign(:event_id, event_uuid)
       |> assign(:dashboard_path, ~p"/admin?#{[event_id: event_uuid]}")
       |> assign(:round_id, nil)
       |> assign(:courses, list_active_courses())
       |> assign(:selected_course_id, nil)
       |> assign(:course_holes, [])
       |> assign(:tee_sets, [])
       |> assign(:tee_profiles, [])}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(
           :error,
           "You are not allowed to configure the course catalog for this Event."
         )
         |> push_navigate(to: ~p"/admin")}
    end
  end

  @impl true
  def handle_event("create_course", %{"course" => params}, socket) do
    staff = Repo.get!(StaffUser, socket.assigns.current_staff_user.id)
    event_id = socket.assigns.event_id

    case CreateStandardCourse.run(event_id, params, staff) do
      {:ok, course} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           "Course created with 18 holes. Enter the tee marker and ratings below."
         )
         |> assign(:courses, list_active_courses())
         |> assign(:selected_course_id, course.id)
         |> refresh_course_details(course.id)}

      {:error, %Ash.Error.Forbidden{}} ->
        {:noreply,
         put_flash(socket, :error, "Catalog changes require an active Event Admin role.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not create the Course.")}
    end
  end

  @impl true
  def handle_event("select_course", %{"course_id" => course_id}, socket) do
    case Enum.find(socket.assigns.courses, &(&1.id == course_id)) do
      %{id: course_uuid} ->
        {:noreply,
         socket
         |> clear_flash()
         |> assign(:selected_course_id, course_uuid)
         |> refresh_course_details(course_uuid)}

      nil ->
        {:noreply, put_flash(socket, :error, "Choose an active course.")}
    end
  end

  @impl true
  def handle_event("configure_hole", %{"hole" => params}, socket) do
    staff = Repo.get!(StaffUser, socket.assigns.current_staff_user.id)
    event_id = socket.assigns.event_id
    course_id = socket.assigns.selected_course_id

    case InputParsing.parse_positive_integer(params["hole_number"]) do
      {:error, :invalid_input} ->
        {:noreply, put_flash(socket, :error, "Hole number must be a positive integer.")}

      {:ok, hole_number} ->
        attrs = %{course_id: course_id, hole_number: hole_number}

        case GolfCatalog.configure_course_hole(event_id, attrs, actor: staff) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:info, "Course hole saved.")
             |> assign(:course_holes, list_course_holes(course_id))}

          {:error, %Ash.Error.Forbidden{}} ->
            {:noreply,
             put_flash(socket, :error, "Catalog changes require an active Event Admin role.")}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not save the Course hole.")}
        end
    end
  end

  @impl true
  def handle_event("configure_tee_set", %{"tee_set" => params}, socket) do
    staff = Repo.get!(StaffUser, socket.assigns.current_staff_user.id)
    event_id = socket.assigns.event_id
    course_id = socket.assigns.selected_course_id

    attrs = Map.put(params, "course_id", course_id)

    case GolfCatalog.configure_tee_set(event_id, attrs, actor: staff) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, "Tee set saved.")
         |> assign(:tee_sets, list_tee_sets(course_id))}

      {:error, %Ash.Error.Forbidden{}} ->
        {:noreply,
         put_flash(socket, :error, "Catalog changes require an active Event Admin role.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not save the Tee set.")}
    end
  end

  @impl true
  def handle_event("edit_profile", %{"id" => id}, socket) do
    socket = refresh_course_details(socket, socket.assigns.selected_course_id)

    case Enum.find(socket.assigns.tee_profiles, &(&1.id == id)) do
      nil -> {:noreply, put_flash(socket, :error, "Select a saved profile.")}
      profile -> {:noreply, load_profile(clear_flash(socket), profile)}
    end
  end

  def handle_event("new_profile", _, socket), do: {:noreply, draft(clear_flash(socket), %{}, nil)}

  def handle_event("copy_women", _, socket) do
    case selected_profile(socket) do
      nil ->
        {:noreply, put_flash(socket, :error, "Save the starting profile first.")}

      profile ->
        params = profile_params(socket, profile)

        case TeeScorecard.parse(socket.assigns.course_holes, params) do
          {:ok, _, _} ->
            copy = Map.put(params, "rating_label", "Women’s")

            {:noreply,
             draft(clear_flash(socket), copy, nil) |> assign(:copied_from, profile.rating_label)}

          _ ->
            {:noreply,
             put_flash(socket, :error, "Complete and save this scorecard before copying.")}
        end
    end
  end

  def handle_event("review_profile", %{"tee_profile" => params}, socket) do
    {:noreply, assign(clear_flash(socket), card: params, card_error: nil, dirty: true)}
  end

  def handle_event("configure_tee_profile", %{"tee_profile" => params}, socket) do
    %{event_id: event, selected_course_id: course, course_holes: holes, current_staff_user: staff} =
      socket.assigns

    with {:ok, marker, attrs} <- TeeScorecard.parse(holes, params),
         {:ok, profile} <-
           SaveScorecard.run(event, course, marker, attrs, selected_profile(socket), staff) do
      {:noreply,
       socket
       |> refresh_course_details(course)
       |> open_saved_profile(profile.id)
       |> put_flash(:info, "Scorecard saved.")}
    else
      {:error, reason} ->
        {:noreply, assign(socket, card: params, dirty: true, card_error: card_error(reason))}
    end
  end

  defp selected_profile(socket) do
    Enum.find(socket.assigns.tee_profiles, &(&1.id == socket.assigns.editing_id))
  end

  defp open_saved_profile(socket, id) do
    load_profile(socket, Enum.find(socket.assigns.tee_profiles, &(&1.id == id)))
  end

  defp card_error(:stale_profile),
    do:
      "This scorecard changed since you opened it. Select the saved profile again to reload it, then reapply your changes."

  defp card_error(:profile_exists),
    do:
      "That marker and profile already exist. Choose a different name or open the saved profile to edit it."

  defp card_error(%Ash.Error.Forbidden{}),
    do: "Only an active event administrator can save a scorecard."

  defp card_error(message) when is_binary(message), do: message

  defp card_error(_),
    do: "Could not save this scorecard. Check the ratings and any plus stroke order."

  defp draft(socket, params, id) do
    assign(socket, card: params, editing_id: id, copied_from: nil, dirty: false, card_error: nil)
  end

  defp load_profile(socket, profile),
    do: draft(socket, profile_params(socket, profile), profile.id)

  defp profile_params(socket, profile) do
    tee = Enum.find(socket.assigns.tee_sets, &(&1.id == profile.tee_set_id))
    TeeScorecard.from_profile(profile, tee.name)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @current_staff_user}}>
      <AppShell.staff
        flash={@flash}
        page_title={@page_title}
        eyebrow="Event workspace"
        current_staff_user={@current_staff_user}
        current_path={@current_path}
        dashboard_path={@dashboard_path}
        event_id={@event_id}
        breadcrumbs={[
          %{label: "Dashboard", href: @dashboard_path},
          %{label: "Course setup"}
        ]}
      >
        <section id="course-setup" class="space-y-5">
          <div class="course-panel">
            <.form id="course-select-form" for={%{}} phx-change="select_course">
              <.input
                id="course-select"
                name="course_id"
                type="select"
                label="Use an existing course"
                value={@selected_course_id}
                class="course-control"
                options={Enum.map(@courses, &{&1.name, &1.id})}
                prompt="Choose a course"
              />
            </.form>
            <details id="new-course" open={is_nil(@selected_course_id)}>
              <summary class="cursor-pointer py-3 font-semibold text-fairway">
                Create a new course
              </summary>
              <.form
                id="course-create-form"
                for={%{}}
                phx-submit="create_course"
                class="grid items-end gap-3 sm:grid-cols-[1fr_1fr_auto]"
              >
                <.input
                  name="course[name]"
                  label="Course name"
                  value=""
                  required
                  class="course-control"
                />
                <.input
                  name="course[location]"
                  label="Location"
                  value=""
                  required
                  class="course-control"
                />
                <button id="course-create-button" class="course-action" phx-disable-with="Creating…">Create course</button>
              </.form>
            </details>
          </div>
          <%= if @selected_course_id do %>
            <div class="course-panel space-y-3">
              <div class="flex flex-wrap items-center justify-between gap-2">
                <h2 class="text-xl font-semibold">Tee profiles</h2>
                <button
                  :if={@tee_profiles != []}
                  type="button"
                  class="course-secondary"
                  phx-click="new_profile"
                  data-confirm={@dirty && "Discard unsaved scorecard changes?"}
                >New profile</button>
              </div>
              <div id="tee-profile-list" class="flex flex-wrap gap-2">
                <button
                  :for={profile <- @tee_profiles}
                  type="button"
                  phx-click="edit_profile"
                  phx-value-id={profile.id}
                  aria-pressed={to_string(@editing_id == profile.id)}
                  class="course-secondary aria-pressed:bg-fairway-soft"
                  data-confirm={@dirty && "Discard unsaved scorecard changes?"}
                >
                  {profile.marker} · {profile.rating_label} · Par {profile.total_par}
                </button>
              </div>
              <.link
                :if={@tee_profiles != []}
                id="continue-to-round"
                class="course-action inline-block"
                data-confirm={@dirty && "Discard unsaved scorecard changes?"}
                navigate={~p"/admin?#{[event_id: @event_id, course_id: @selected_course_id]}"}
              >Use this course for a round</.link>
              <details>
                <summary class="cursor-pointer py-2 text-sm font-medium">
                  Manage physical holes and tee markers
                </summary>
                <ol id="course-hole-list" class="flex flex-wrap gap-2 py-3 text-sm">
                  <li :for={hole <- @course_holes}>Hole {hole.hole_number}</li>
                </ol>
                <div class="grid gap-3 sm:grid-cols-2">
                  <.form id="course-hole-form" for={%{}} phx-submit="configure_hole">
                    <.input
                      name="hole[hole_number]"
                      type="number"
                      label="Additional hole number"
                      min="1"
                      required
                      value=""
                      class="course-control"
                    />
                    <button id="course-hole-save-button" class="course-secondary">Add hole</button>
                  </.form>
                  <.form id="tee-set-form" for={%{}} phx-submit="configure_tee_set">
                    <.input
                      name="tee_set[name]"
                      label="Physical marker"
                      required
                      value=""
                      class="course-control"
                    />
                    <button id="tee-set-save-button" class="course-secondary">Add marker</button>
                  </.form>
                </div>
              </details>
            </div>
            <.scorecard
              :if={@course_holes != []}
              holes={@course_holes}
              card={@card}
              tee_sets={@tee_sets}
              editing_id={@editing_id}
              copied_from={@copied_from}
              dirty={@dirty}
              error={@card_error}
              allocation={TeeScorecard.allocation(@course_holes, @card)}
            />
          <% end %>
        </section>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp scorecard(assigns) do
    ~H"""
    <.form
      id="tee-profile-form"
      for={%{}}
      phx-change="review_profile"
      phx-submit="configure_tee_profile"
      class="course-panel space-y-5"
    >
      <div class="flex flex-wrap items-center justify-between gap-3">
        <h2 class="text-xl font-semibold">
          {if @editing_id, do: "Saved scorecard", else: "New scorecard"}
        </h2>
        <button
          :if={@editing_id && !@dirty}
          id="copy-women"
          type="button"
          class="course-action"
          phx-click="copy_women"
        >
          Create women’s profile from this card
        </button>
      </div>
      <p
        :if={@copied_from}
        id="copy-notice"
        tabindex="-1"
        phx-mounted={JS.focus()}
        class="rounded-lg bg-fairway-soft p-3 text-fairway"
      >
        Copied from {@copied_from}. Review the marker, ratings and holes before saving this separate profile.
      </p>
      <div class="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <.input
          name="tee_profile[marker]"
          label="Tee marker"
          list="tee-markers"
          class="course-control"
          value={@card["marker"]}
          required
        />
        <datalist id="tee-markers"><option :for={tee <- @tee_sets} value={tee.name} /></datalist>
        <.input
          name="tee_profile[rating_label]"
          label="Profile name"
          class="course-control"
          value={@card["rating_label"]}
          required
        />
        <.input
          name="tee_profile[course_rating]"
          type="number"
          label="Course rating"
          class="course-control"
          min="0.1"
          step="0.1"
          value={@card["course_rating"]}
          required
        />
        <.input
          name="tee_profile[slope_rating]"
          type="number"
          label="Slope rating"
          class="course-control"
          min="55"
          max="155"
          value={@card["slope_rating"]}
          required
        />
      </div>
      <div class="flex flex-wrap items-center justify-between gap-2 border-t border-line pt-4">
        <h3 class="font-semibold">Hole ratings</h3>
        <output id="total-par" class="font-semibold">Total par {TeeScorecard.par(@holes, @card)}</output>
      </div>
      <div :if={@allocation.missing != []} class="text-sm" aria-live="polite">
        <p :if={@allocation.duplicates != []} class="font-semibold text-red-700 dark:text-red-300">
          Repeated stroke indexes: {Enum.join(@allocation.duplicates, ", ")}
        </p>
        Unused stroke indexes: {Enum.join(@allocation.missing, ", ")}
      </div>
      <div id="tee-profile-hole-ratings" class="grid gap-5 xl:grid-cols-2">
        <fieldset :for={{nine, i} <- Enum.with_index(Enum.chunk_every(@holes, 9))} class="min-w-0">
          <legend class="w-full rounded-lg bg-fairway-soft px-3 py-2 font-semibold text-fairway">
            {nine_label(i)} · Par {TeeScorecard.par(nine, @card)}
          </legend>
          <div class="hole-row text-xs font-semibold" aria-hidden="true">
            <span>Hole</span><span>Par</span><span>Index</span><span>Metres</span>
          </div>
          <.hole_row
            :for={hole <- nine}
            hole={hole}
            row={TeeScorecard.row(@card, hole)}
            standard={length(@holes) == 18}
            duplicates={@allocation.duplicates}
          />
        </fieldset>
      </div>
      <details>
        <summary class="cursor-pointer py-2">Plus stroke order (optional)</summary>
        <p class="text-sm">Leave blank or use each order from 1 to 8 once.</p>
        <div class="grid grid-cols-3 gap-2 sm:grid-cols-6">
          <.input
            :for={hole <- @holes}
            type="number"
            min="1"
            max="8"
            label={"Hole #{hole.hole_number}"}
            class="course-control"
            name={"tee_profile[hole_ratings][#{hole.id}][plus_stroke_order]"}
            value={TeeScorecard.row(@card, hole)["plus_stroke_order"]}
          />
        </div>
      </details>
      <p :if={@error} role="alert" id="scorecard-error" class="rounded-lg bg-red-50 p-3 text-red-950">
        {@error}
      </p>
      <div class="flex flex-wrap items-center justify-between gap-3">
        <button
          :if={@editing_id && !@dirty}
          type="button"
          phx-click="copy_women"
          class="course-secondary"
        >Copy to women’s profile</button>
        <span :if={!@editing_id || @dirty} class="text-sm">Check the values against the course scorecard.</span>
        <button id="tee-profile-save-button" class="course-action" phx-disable-with="Saving…">{if @editing_id,
          do: "Save changes",
          else: "Save profile"}</button>
      </div>
    </.form>
    """
  end

  defp nine_label(0), do: "Front nine"
  defp nine_label(1), do: "Back nine"
  defp nine_label(i), do: "Section #{i + 1}"

  defp hole_row(assigns) do
    assigns = assign(assigns, :prefix, "tee_profile[hole_ratings][#{assigns.hole.id}]")

    ~H"""
    <div class="hole-row" id={"card-hole-#{@hole.hole_number}"}>
      <span class="font-semibold">{@hole.hole_number}</span>
      <.input
        type="select"
        name={@prefix <> "[par]"}
        aria-label={"Hole #{@hole.hole_number} par"}
        class="course-control"
        value={@row["par"]}
        options={Enum.to_list(3..7)}
        prompt="–"
        required
      />
      <%= if @standard do %>
        <.input
          type="select"
          name={@prefix <> "[stroke_index]"}
          aria-label={"Hole #{@hole.hole_number} stroke index"}
          class="course-control"
          aria-invalid={to_string(@row["stroke_index"] in @duplicates)}
          value={@row["stroke_index"]}
          options={Enum.to_list(1..18)}
          prompt="–"
          required
        />
      <% else %>
        <.input
          type="number"
          name={@prefix <> "[stroke_index]"}
          aria-label={"Hole #{@hole.hole_number} stroke index"}
          class="course-control"
          min="1"
          value={@row["stroke_index"]}
          required
        />
      <% end %>
      <.input
        type="number"
        name={@prefix <> "[distance_m]"}
        aria-label={"Hole #{@hole.hole_number} metres"}
        class="course-control"
        min="1"
        value={@row["distance_m"]}
      />
    </div>
    """
  end

  defp refresh_course_details(socket, course_id) do
    socket
    |> draft(%{"rating_label" => "Men’s"}, nil)
    |> assign(
      course_holes: list_course_holes(course_id),
      tee_sets: list_tee_sets(course_id),
      tee_profiles: list_tee_profiles(course_id)
    )
  end

  defp list_active_courses do
    Repo.query!(
      "SELECT id::text, name, location FROM courses WHERE status = 'active' ORDER BY inserted_at DESC"
    ).rows
    |> Enum.map(fn [id, name, location] ->
      %{id: id, name: Enum.join(Enum.reject([name, location], &is_nil/1), " · ")}
    end)
  end

  defp list_course_holes(course_id) do
    Repo.query!(
      "SELECT id::text, hole_number FROM course_holes WHERE course_id = $1::uuid ORDER BY hole_number",
      [Ecto.UUID.dump!(course_id)]
    ).rows
    |> Enum.map(fn [id, hole_number] -> %{id: Ecto.UUID.cast!(id), hole_number: hole_number} end)
  end

  defp list_tee_sets(course_id) do
    Repo.query!(
      "SELECT id::text, name FROM tee_sets WHERE course_id = $1::uuid ORDER BY name",
      [Ecto.UUID.dump!(course_id)]
    ).rows
    |> Enum.map(fn [id, name] -> %{id: Ecto.UUID.cast!(id), name: name} end)
  end

  defp list_tee_profiles(course_id) do
    import Ecto.Query

    Repo.all(
      from p in GolfCatalog.TeeRatingProfile,
        join: t in GolfCatalog.TeeSet,
        on: t.id == p.tee_set_id,
        where: t.course_id == ^course_id,
        order_by: [t.name, p.rating_label],
        select: {p, t.name}
    )
    |> Enum.map(fn {profile, marker} -> Map.put(profile, :marker, marker) end)
  end
end
