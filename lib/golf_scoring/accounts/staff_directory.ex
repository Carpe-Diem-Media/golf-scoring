defmodule GolfScoring.Accounts.StaffDirectory do
  @moduledoc "Staff management reads scoped to the current administrator's authority."
  import Ecto.Query
  alias GolfScoring.Accounts
  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.{EventStaffAssignment, StaffUser}
  alias GolfScoring.Repo

  # Both lists include the authorised caller, so an empty result means access was lost.
  def accounts(%StaffUser{id: actor}) do
    Repo.all(
      from u in StaffUser,
        join: a in StaffUser,
        on: a.id == ^actor and a.status == :active and a.system_admin,
        order_by: u.email,
        select: struct(u, [:id, :email, :status, :system_admin])
    )
  end

  def assignments(%StaffUser{id: actor}, event) do
    case Ecto.UUID.cast(event) do
      {:ok, id} ->
        Repo.all(
          from role in EventStaffAssignment,
            join: admin in EventStaffAssignment,
            on:
              admin.event_id == role.event_id and admin.staff_user_id == ^actor and
                admin.role == :event_admin and admin.status == :active,
            join: a in StaffUser,
            on: a.id == admin.staff_user_id and a.status == :active,
            join: u in StaffUser,
            on: u.id == role.staff_user_id,
            where: role.event_id == ^id and role.status == :active,
            order_by: [u.email, role.role],
            select: %{assignment: role, email: u.email, status: u.status}
        )

      :error ->
        []
    end
  end

  # Resolve an exact email without exposing a directory of other events' staff.
  def assign(%StaffUser{} = actor, event, email, role) when is_binary(email) do
    with true <- ActiveEventRole.authorized?(actor.id, event, :event_admin),
         id when not is_nil(id) <-
           Repo.one(
             from u in StaffUser,
               where: u.email == ^String.trim(email) and u.status == :active,
               select: u.id
           ) do
      Accounts.assign_event_staff_role(%{event_id: event, staff_user_id: id, role: role},
        actor: actor
      )
    else
      _ -> {:error, :unavailable}
    end
  end
end
