defmodule GolfScoringWeb.Admin.DashboardEventCreationTest do
  use GolfScoringWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Accounts.EventStaffAssignment
  alias GolfScoring.Accounts.StaffUser
  alias GolfScoring.Audit.AuditEvent
  alias GolfScoring.Competition.Event
  alias GolfScoring.Competition.Round
  alias GolfScoring.Repo
  alias GolfScoringWeb.Admin.Components

  require Ash.Query

  @password "GLS-13 synthetic staff passphrase 2026"
  @sign_in_form "#staffuser-password-sign-in-with-password"

  setup context do
    owner = Sandbox.start_owner!(Repo, shared: true, isolation: context[:isolation])
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    :ok
  end

  test "active SYSTEM_ADMIN can create an Event from the admin dashboard", %{conn: conn} do
    admin = create_system_admin!()
    conn = authenticate(conn, admin.email)

    events_before = event_count()

    {:ok, view, html} = live(conn, "/admin")
    assert html =~ ~s(id="staff-application-shell")
    assert has_element?(view, "#staff-shell-nav")
    assert has_element?(view, "#staff-nav-dashboard[aria-current=\"page\"]")
    assert has_element?(view, "#create-event-button")
    assert render_click(element(view, "#create-event-button")) =~ "Event created"

    assert event_count() == events_before + 1

    event =
      Event
      |> Ash.Query.sort(inserted_at: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(authorize?: false)

    assert event.state == :draft
    assert has_element?(view, "#last-created-event[data-event-id=\"#{event.id}\"]")

    assert [assignment] =
             EventStaffAssignment
             |> Ash.Query.filter(event_id == ^event.id and staff_user_id == ^admin.id)
             |> Ash.read!(authorize?: false)

    assert assignment.role == :event_admin
    assert assignment.status == :active

    assert [audit] =
             AuditEvent
             |> Ash.Query.filter(
               target_type == "event" and target_id == ^event.id and action == "event_created"
             )
             |> Ash.read!(authorize?: false)

    assert audit.actor_staff_user_id == admin.id
  end

  @tag isolation: "REPEATABLE READ"
  test "publishing shows the event name and playing date after reload", %{conn: conn} do
    admin = create_system_admin!()
    conn = authenticate(conn, admin.email)
    {:ok, view, _} = live(conn, "/admin")
    render_click(element(view, "#create-event-button"))
    %{event_id: id} = Repo.get_by!(EventStaffAssignment, staff_user_id: admin.id)
    assert has_element?(view, "#publication-blocker", "Add a round")
    refute has_element?(view, "#publish-event")

    {:ok, course} =
      GolfScoring.GolfCatalog.create_course(id, %{name: "Links", location: "ZA"}, actor: admin)

    {:ok, _} = GolfScoring.Competition.create_round(id, course.id, actor: admin)
    path = "/admin?event_id=#{id}"
    {:ok, ready, _} = live(conn, path)
    {:ok, stale, _} = live(conn, path)
    attrs = %{event_name: "Summer Cup", playing_date: "2027-01-16"}
    assert ready |> form("#publish-event", attrs) |> render_submit() =~ "Event published"

    assert stale |> form("#publish-event", %{attrs | event_name: "Old name"}) |> render_submit() =~
             "Could not publish"

    {:ok, reloaded, _} = live(conn, path)
    refute has_element?(reloaded, "#publish-event")
    assert has_element?(reloaded, "#event-operations", "Summer Cup")
    assert has_element?(reloaded, "#event-operations", "16 Jan 2027")
    assert has_element?(reloaded, "#event-operations", "Published")
  end

  test "an empty catalog directs admins to course setup" do
    event = %{id: Ecto.UUID.generate(), admin?: true, state: :draft, name: nil}

    html =
      render_component(&Components.operations/1,
        data: %{selected: event, events: [], rounds: [], courses: []},
        requested: event.id
      )

    assert html =~ "Cancel this event and all rounds?"
    assert html =~ "Set up a course before creating a round"
    assert html =~ "/admin/events/#{event.id}/course-setup"
    refute html =~ ~s(id="create-round")
  end

  # Dashboard standings require a repeatable-read snapshot when the first round appears.
  @tag isolation: "REPEATABLE READ"
  test "an admin can return from course setup and start a draft for the selected event", %{
    conn: conn
  } do
    admin = create_system_admin!()
    conn = authenticate(conn, admin.email)
    {:ok, dashboard, _} = live(conn, "/admin")
    render_click(element(dashboard, "#create-event-button"))
    %{event_id: event_id} = Repo.get_by!(EventStaffAssignment, staff_user_id: admin.id)
    render_click(element(dashboard, "#create-event-button"))
    {:ok, dashboard, _} = live(conn, "/admin?event_id=#{event_id}")
    name = "Pilot Links #{Ecto.UUID.generate()}"

    {:ok, setup, _} =
      dashboard
      |> element("#event-operations a[href$='/course-setup']")
      |> render_click()
      |> follow_redirect(conn)

    setup
    |> form("#course-create-form", course: %{name: name, location: "Cape Town"})
    |> render_submit()

    course = Repo.get_by!(GolfScoring.GolfCatalog.Course, name: name)

    {:ok, view, _} =
      setup
      |> element("#staff-breadcrumbs a")
      |> render_click()
      |> follow_redirect(conn, "/admin?event_id=#{event_id}")

    assert has_element?(view, "#create-round option", name)

    assert render_submit(view, "create_round", %{
             "event_id" => Ecto.UUID.generate(),
             "course_id" => course.id
           }) =~ "Could not create"

    refute Repo.get_by(Round, event_id: event_id)

    result = view |> form("#create-round", course_id: course.id) |> render_submit()
    round = Repo.get_by!(Round, event_id: event_id)
    assert {round.state, round.event_id, round.course_id} == {:draft, event_id, course.id}

    assert {:ok, setup, _} =
             follow_redirect(result, conn, "/admin/events/#{event_id}/rounds/#{round.id}/setup")

    assert has_element?(setup, "#round-state", "draft")
    assert has_element?(setup, "#staff-nav-dashboard[href='/admin?event_id=#{event_id}']")

    {:ok, returned, _} =
      setup
      |> element("#staff-breadcrumbs a", "Dashboard")
      |> render_click()
      |> follow_redirect(conn, "/admin?event_id=#{event_id}")

    assert has_element?(returned, "#operations-#{round.id}", name)
    assert has_element?(returned, "#operations-#{round.id}", "Registration blockers (1)")
    assert has_element?(returned, "#mark-ready-#{round.id}[disabled]")
  end

  test "a course archived after loading the dashboard cannot be used", %{conn: conn} do
    admin = create_system_admin!()
    conn = authenticate(conn, admin.email)
    {:ok, view, _} = live(conn, "/admin")
    render_click(element(view, "#create-event-button"))
    %{event_id: event_id} = Repo.get_by!(EventStaffAssignment, staff_user_id: admin.id)

    {:ok, course} =
      GolfScoring.GolfCatalog.create_course(event_id, %{name: "Old Links", location: "ZA"},
        actor: admin
      )

    render_click(view, "refresh")
    Repo.query!("UPDATE courses SET status='archived' WHERE id=$1", [Ecto.UUID.dump!(course.id)])

    assert view |> form("#create-round", course_id: course.id) |> render_submit() =~
             "Could not create"

    refute Repo.get_by(Round, event_id: event_id)
    refute has_element?(view, "#create-round option[value='#{course.id}']")
  end

  test "ordinary active staff cannot create an Event from the admin dashboard", %{conn: conn} do
    staff = create_staff_user!()
    conn = authenticate(conn, staff.email)
    events_before = event_count()

    {:ok, view, _html} = live(conn, "/admin")
    refute has_element?(view, "#create-event-button")
    assert has_element?(view, "#create-event-unavailable")
    assert event_count() == events_before
  end

  test "unauthenticated browsers cannot reach the admin dashboard", %{conn: conn} do
    conn = get(conn, "/admin")
    assert redirected_to(conn) == "/admin/sign-in"
  end

  defp authenticate(conn, email) do
    {:ok, view, _html} = live(conn, "/admin/sign-in")

    form =
      form(view, @sign_in_form, %{
        "staffuser" => %{"email" => to_string(email), "password" => @password}
      })

    assert render_submit(form) =~ "phx-trigger-action"
    conn = follow_trigger_action(form, conn)
    assert redirected_to(conn) == "/admin"
    conn
  end

  defp create_staff_user! do
    email = "gls13-web-#{System.unique_integer([:positive])}@example.com"

    StaffUser
    |> Ash.Changeset.for_create(:provision_staff_user, %{
      email: email,
      password: @password,
      password_confirmation: @password
    })
    |> Ash.create!(authorize?: false)
  end

  defp create_system_admin! do
    staff = create_staff_user!()

    Repo.query!("UPDATE staff_users SET system_admin = TRUE WHERE id = $1::uuid", [
      Ecto.UUID.dump!(staff.id)
    ])

    Repo.get!(StaffUser, staff.id)
  end

  defp event_count do
    [[count]] = Repo.query!("SELECT count(*) FROM events").rows
    count
  end
end
