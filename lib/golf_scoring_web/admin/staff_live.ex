defmodule GolfScoringWeb.Admin.StaffLive do
  @moduledoc false
  use GolfScoringWeb, :live_view
  alias GolfScoring.Accounts
  alias GolfScoring.Accounts.Services.ProvisionStaffUser
  alias GolfScoring.Accounts.StaffDirectory

  @roles [:event_admin, :competition_manager, :registration_staff, :scoring_support]

  @impl true
  def mount(params, _session, socket) do
    event = if socket.assigns.live_action == :roles, do: Map.fetch!(params, "event_id")

    {:ok,
     socket
     |> assign(
       staff: socket.assigns.current_staffuser,
       event_id: event,
       notice: nil,
       current_path: if(event, do: ~p"/admin/events/#{event}/staff", else: ~p"/admin/staff"),
       roles: Enum.map(@roles, &{Phoenix.Naming.humanize(&1), &1})
     )
     |> reload()}
  end

  defp reload(socket) do
    %{staff: actor, event_id: event} = socket.assigns

    rows =
      if event, do: StaffDirectory.assignments(actor, event), else: StaffDirectory.accounts(actor)

    assign(socket, :rows, rows)
  end

  @impl true
  def handle_event(action, params, socket) do
    result = perform(socket.assigns, action, params)
    {:noreply, socket |> assign(:notice, feedback(result)) |> reload()}
  end

  defp perform(%{rows: []}, _, _), do: {:error, :unavailable}

  defp perform(%{live_action: :accounts, staff: actor}, "provision", %{"staff" => values})
       when is_map(values) do
    ProvisionStaffUser.provision(actor, %{
      email: values["email"],
      password: values["password"],
      password_confirmation: values["password_confirmation"]
    })
  end

  defp perform(%{live_action: :accounts} = scope, action, %{"id" => id}) do
    case Enum.find(scope.rows, &(&1.id == id)) do
      nil -> {:error, :unavailable}
      target -> change_account(action, target, scope.staff)
    end
  end

  defp perform(%{live_action: :roles} = scope, "assign_role", %{"email" => email, "role" => value})
       when is_binary(email) do
    case Enum.find(@roles, &(Atom.to_string(&1) == value)) do
      nil -> {:error, :unavailable}
      role -> StaffDirectory.assign(scope.staff, scope.event_id, email, role)
    end
  end

  defp perform(%{live_action: :roles} = scope, "revoke_role", %{"id" => id}) do
    case Enum.find(scope.rows, &(&1.assignment.id == id)) do
      nil -> {:error, :unavailable}
      row -> Accounts.revoke_event_staff_role(row.assignment, actor: scope.staff)
    end
  end

  defp perform(_, _, _), do: {:error, :unavailable}

  defp change_account("grant", user, actor), do: Accounts.grant_system_admin(user, actor: actor)
  defp change_account("revoke", user, actor), do: Accounts.revoke_system_admin(user, actor: actor)
  defp change_account("suspend", user, actor), do: Accounts.suspend_staff_user(user, actor: actor)

  defp change_account("reactivate", user, actor),
    do: Accounts.reactivate_staff_user(user, actor: actor)

  defp change_account("disable", user, actor), do: Accounts.disable_staff_user(user, actor: actor)
  defp change_account(_, _, _), do: {:error, :unavailable}

  defp feedback({:ok, _}), do: "Changes saved."
  defp feedback({:error, :email_already_exists}), do: "A staff account already uses this email."

  defp feedback({:error, :invalid_credentials}),
    do: "Check the email and matching passwords of at least 15 characters."

  defp feedback({:error, %Ash.Error.Invalid{errors: errors}}) do
    Enum.find_value(errors, "Changes were not saved. Check the staff account and role.", fn
      %{message: "cannot revoke the final effective EventAdmin assignment"} ->
        "Assign another active event admin before removing this role."

      %{message: message}
      when message in [
             "cannot remove the last active SYSTEM_ADMIN",
             "cannot revoke the last active SYSTEM_ADMIN"
           ] ->
        "At least one active system admin must remain."

      _ ->
        nil
    end)
  end

  defp feedback(_), do: "Changes were not saved. Check the staff account and role."

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        current_staff_user={@staff}
        event_id={@event_id}
        current_path={@current_path}
        page_title={if @event_id, do: "Event roles", else: "Staff accounts"}
      >
        <p :if={@rows == []} id="staff-unavailable" role="alert">Staff management is unavailable.</p>
        <div
          :if={@rows != []}
          class="max-w-3xl space-y-5 [overflow-wrap:anywhere] [&_.label]:text-base-content"
        >
          <p :if={@notice} role="status">{@notice}</p>
          <section :if={@live_action == :accounts} id="global-staff">
            <p>System admins manage accounts. Event access requires a separate role.</p>
            <details id={"provision-panel-#{length(@rows)}"} class="my-4">
              <summary class="min-h-11 cursor-pointer py-2 font-semibold focus-visible:outline-2">
                Add staff account
              </summary>
              <form method="post" id="provision-staff" phx-submit="provision" class="max-w-md">
                <.input
                  name="staff[email]"
                  id="new-email"
                  label="Staff email"
                  type="email"
                  value=""
                  required
                  class={field()}
                />
                <.input
                  name="staff[password]"
                  id="new-password"
                  label="Password (at least 15 characters)"
                  type="password"
                  autocomplete="new-password"
                  minlength="15"
                  value=""
                  required
                  class={field()}
                />
                <.input
                  name="staff[password_confirmation]"
                  id="confirm-password"
                  label="Confirm password"
                  type="password"
                  autocomplete="new-password"
                  minlength="15"
                  value=""
                  required
                  class={field()}
                />
                <button class={control()}>Create account</button>
              </form>
            </details>
            <ul class="divide-y divide-base-300 border-y border-base-300">
              <li :for={u <- @rows} id={"account-#{u.id}"} class="space-y-2 py-4">
                <h2 class="staff-email font-semibold">{to_string(u.email)}</h2>
                <p>{Phoenix.Naming.humanize(u.status)}{if u.system_admin, do: " (system admin)"}</p>
                <div class="flex flex-wrap gap-2">
                  <.action
                    :if={u.status == :active && !u.system_admin}
                    user={u}
                    event="grant"
                    label="Grant system admin"
                  />
                  <.action :if={u.system_admin} user={u} event="revoke" label="Revoke system admin" />
                  <.action :if={u.status == :active} user={u} event="suspend" label="Suspend" />
                  <.action
                    :if={u.status == :suspended}
                    user={u}
                    event="reactivate"
                    label="Reactivate"
                  />
                  <.action
                    :if={u.status != :disabled}
                    user={u}
                    event="disable"
                    label="Disable permanently"
                  />
                </div>
              </li>
            </ul>
          </section>
          <section :if={@live_action == :roles} id="event-staff">
            <form method="post" id="assign-role" phx-submit="assign_role" class="max-w-md">
              <.input
                id="role-email"
                name="email"
                label="Existing staff email"
                type="email"
                value=""
                required
                class={field()}
              />
              <.input
                id="role"
                name="role"
                label="Event role"
                type="select"
                prompt="Choose a role"
                options={@roles}
                value=""
                required
                class={field()}
              />
              <button class={control()}>Assign role</button>
            </form>
            <ul class="mt-6 divide-y divide-base-300 border-y border-base-300">
              <li
                :for={row <- @rows}
                id={"assignment-#{row.assignment.id}"}
                class="flex flex-wrap items-center justify-between gap-3 py-4"
              >
                <div>
                  <h2 class="staff-email font-semibold">{to_string(row.email)}</h2>
                  <p>{Phoenix.Naming.humanize(row.assignment.role)} ({row.status})</p>
                </div>
                <button
                  phx-click="revoke_role"
                  phx-value-id={row.assignment.id}
                  data-confirm={"Remove the #{Phoenix.Naming.humanize(row.assignment.role)} role from #{row.email}?"}
                  class={control()}
                >Remove role</button>
              </li>
            </ul>
          </section>
        </div>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp action(assigns) do
    ~H"""
    <button
      phx-click={@event}
      phx-value-id={@user.id}
      data-confirm={"#{@label} for #{@user.email}?"}
      class={control()}
    >{@label}</button>
    """
  end

  defp control,
    do:
      "min-h-11 border border-base-content px-4 py-2 text-sm font-semibold hover:bg-base-200 active:bg-base-300 disabled:cursor-wait focus-visible:outline-2 focus-visible:outline-offset-2"

  defp field,
    do:
      "block min-h-11 w-full border border-base-content bg-base-100 px-3 py-2 text-base focus-visible:outline-2 focus-visible:outline-offset-2"
end
