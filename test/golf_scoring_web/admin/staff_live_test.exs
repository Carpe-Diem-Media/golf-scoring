defmodule GolfScoringWeb.Admin.StaffLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias GolfScoring.Accounts.{EventStaffAssignment, StaffUser}
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures
  alias GolfScoringWeb.StandingsFixtures, as: Staff

  setup %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    %{conn: Staff.authenticate(conn, f.admin.email), f: f}
  end

  test "event admins see only event roles and cannot remove the final admin", %{conn: conn, f: f} do
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#event-staff", to_string(f.admin.email))
    refute has_element?(view, "#global-staff")

    assert view |> element("[phx-click=revoke_role]") |> render_click() =~
             "another active event admin"

    {:ok, denied, _} = live(conn, "/admin/staff?event_id=#{f.event.id}")
    assert has_element?(denied, "#staff-unavailable")
  end

  test "system admin provisions and manages a staff account through audited actions", %{
    conn: conn,
    f: f
  } do
    system_admin(f, true)
    {:ok, view, _} = live(conn, "/admin/staff")
    refute has_element?(view, "#provision-staff[phx-submit]")

    assert has_element?(
             view,
             "#provision-staff[method=post][action='/admin/staff'] input[name=_csrf_token]"
           )

    email = "desk-#{Ecto.UUID.generate()}@example.test"
    password = Ecto.UUID.generate()

    response =
      view
      |> form("#provision-staff",
        staff: %{email: email, password: password, password_confirmation: password}
      )
      |> submit_form(conn)

    assert redirected_to(response) == "/admin/staff"
    {:ok, view, html} = live(response, "/admin/staff")
    assert html =~ "Staff account created"
    refute html =~ password
    assert html =~ email
    user = Repo.get_by!(StaffUser, email: email)
    refute user.system_admin
    refute html =~ user.hashed_password

    for {action, state, admin} <- [
          {"grant", :active, true},
          {"revoke", :active, false},
          {"suspend", :suspended, false},
          {"reactivate", :active, false},
          {"disable", :disabled, false}
        ] do
      view |> element("#account-#{user.id} [phx-click=#{action}]") |> render_click()
      assert %{status: ^state, system_admin: ^admin} = Repo.get!(StaffUser, user.id)
    end

    assert audit(f, user.id) ==
             ~w(staff_user_disabled staff_user_provisioned staff_user_reactivated staff_user_suspended system_admin_granted system_admin_revoked)
  end

  test "last active system admin cannot be suspended, disabled or revoked", %{conn: conn, f: f} do
    system_admin(f, true)
    {:ok, view, _} = live(conn, "/admin/staff")

    for action <- ["suspend", "disable", "revoke"] do
      assert render_click(view, action, %{"id" => f.admin.id}) =~
               "one active system admin must remain"
    end

    assert %{status: :active, system_admin: true} = Repo.get!(StaffUser, f.admin.id)
  end

  test "event roles use an exact staff email and reject global and foreign actions", %{
    conn: conn,
    f: f
  } do
    other = Fixtures.setup_submit_fixture!(2)

    foreign =
      Repo.get_by!(EventStaffAssignment, event_id: other.event.id, staff_user_id: other.admin.id)

    email = to_string(other.admin.email)
    {:ok, view, html} = live(conn, path(f))
    refute html =~ email
    render_click(view, "grant", %{"id" => other.admin.id})
    refute Repo.get!(StaffUser, other.admin.id).system_admin
    render_click(view, "revoke_role", %{"id" => foreign.id})
    assert Repo.get!(EventStaffAssignment, foreign.id).status == :active
    render_submit(view, "assign_role", %{"email" => email, "role" => "system_admin"})
    refute has_element?(view, "#event-staff li", email)
    view |> form("#assign-role", email: email, role: "registration_staff") |> render_submit()
    assert has_element?(view, "#event-staff li", email)

    assignment =
      Repo.get_by!(EventStaffAssignment, event_id: f.event.id, staff_user_id: other.admin.id)

    assert assignment.role == :registration_staff
    view |> element("#assignment-#{assignment.id} button") |> render_click()
    refute has_element?(view, "#event-staff li", email)
    assert Repo.get!(EventStaffAssignment, assignment.id).status == :revoked
    assert "event_staff_role_assigned" in audit(f, f.event.id)
    assert "event_staff_role_revoked" in audit(f, f.event.id)
  end

  test "system authority cannot access unrelated events or survive revocation", %{
    conn: conn,
    f: f
  } do
    other = Fixtures.setup_submit_fixture!(2)
    system_admin(f, true)
    {:ok, denied, html} = live(conn, path(other))
    assert has_element?(denied, "#staff-unavailable")
    refute html =~ to_string(other.admin.email)
    {:ok, view, _} = live(conn, "/admin/staff")
    system_admin(f, false)
    html = render_click(view, "grant", %{"id" => other.admin.id})
    refute html =~ to_string(other.admin.email)
    assert has_element?(view, "#staff-unavailable")
    refute Repo.get!(StaffUser, other.admin.id).system_admin
  end

  test "a revoked event role clears the roster on the next action", %{conn: conn, f: f} do
    {:ok, view, _} = live(conn, path(f))
    Staff.role!(f, "event_admin", "revoked")

    render_submit(view, "assign_role", %{
      "email" => to_string(f.admin.email),
      "role" => "scoring_support"
    })

    assert has_element?(view, "#staff-unavailable")
    refute Repo.get_by(EventStaffAssignment, event_id: f.event.id, role: :scoring_support)
  end

  test "provisioning rechecks system authority and never echoes rejected credentials", %{
    conn: conn,
    f: f
  } do
    email = "unapproved-#{Ecto.UUID.generate()}@example.test"
    password = Ecto.UUID.generate()
    attrs = %{"email" => email, "password" => password, "password_confirmation" => password}
    system_admin(f, true)
    {:ok, view, _} = live(conn, "/admin/staff")
    system_admin(f, false)
    rejected = view |> form("#provision-staff", staff: attrs) |> submit_form(conn)
    assert redirected_to(rejected) == "/admin/staff"
    refute Repo.get_by(StaffUser, email: email)
    system_admin(f, true)

    invalid =
      post(conn, "/admin/staff", %{"staff" => %{attrs | "password_confirmation" => "different"}})

    {:ok, _, html} = live(invalid, "/admin/staff")
    assert html =~ "matching passwords"
    refute html =~ password
    refute Repo.get_by(StaffUser, email: email)
  end

  defp system_admin(f, enabled) do
    Repo.query!("UPDATE staff_users SET system_admin=$2 WHERE id=$1", [
      Staff.uuid(f.admin.id),
      enabled
    ])
  end

  defp audit(f, id) do
    Repo.query!(
      "SELECT action FROM audit_events WHERE actor_staff_user_id=$1 AND target_id=$2 ORDER BY action",
      [Staff.uuid(f.admin.id), Staff.uuid(id)]
    ).rows
    |> List.flatten()
  end

  defp path(f), do: "/admin/events/#{f.event.id}/staff"
end
