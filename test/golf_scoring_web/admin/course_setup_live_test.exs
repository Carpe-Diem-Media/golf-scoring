defmodule GolfScoringWeb.Admin.CourseSetupLiveTest do
  use GolfScoringWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  import Ecto.Query

  alias Decimal, as: D
  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Accounts
  alias GolfScoring.Competition.Event
  alias GolfScoring.GolfCatalog.CourseHole
  alias GolfScoring.GolfCatalog.TeeRatingProfile
  alias GolfScoring.Repo

  @password "GLS-14 synthetic staff passphrase 2026"
  @sign_in_form "#staffuser-password-sign-in-with-password"

  setup do
    owner = Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    :ok
  end

  test "active Event Admin can reach course setup and create catalog data", %{conn: conn} do
    event = create_event!()
    admin = create_event_admin!(event)
    conn = authenticate(conn, admin.email)

    {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/course-setup")
    assert has_element?(view, "#course-setup")

    render_submit(
      element(view, "#course-create-form"),
      %{"course" => %{"name" => "Royal Test", "location" => "ZA"}}
    )

    [[course_id]] =
      Repo.query!("SELECT id::text FROM courses WHERE name = 'Royal Test' LIMIT 1").rows

    assert Repo.query!(
             "SELECT hole_number FROM course_holes WHERE course_id = $1::uuid ORDER BY hole_number",
             [Ecto.UUID.dump!(course_id)]
           ).rows == Enum.map(1..18, &[&1])

    render_change(element(view, "#course-select-form"), %{"course_id" => course_id})

    render_submit(element(view, "#course-hole-form"), %{"hole" => %{"hole_number" => "1"}})
    assert has_element?(view, "#course-hole-list")

    render_submit(element(view, "#tee-set-form"), %{"tee_set" => %{"name" => "White"}})
    assert render(view) =~ "White"
  end

  test "Competition Manager without Event Admin cannot mutate catalog", %{conn: conn} do
    event = create_event!()
    admin = create_event_admin!(event)
    manager = create_staff_user!()
    assign_role!(admin, event, manager, :competition_manager)
    conn = authenticate(conn, manager.email)

    assert {:error, {:live_redirect, %{to: "/admin"}}} =
             live(conn, ~p"/admin/events/#{event.id}/course-setup")
  end

  test "SYSTEM_ADMIN without Event assignment is denied", %{conn: conn} do
    event = create_event!()
    _admin = create_event_admin!(event)
    system_admin = create_system_admin!()
    conn = authenticate(conn, system_admin.email)

    assert {:error, {:live_redirect, %{to: "/admin"}}} =
             live(conn, ~p"/admin/events/#{event.id}/course-setup")
  end

  test "unauthenticated users are redirected to sign-in", %{conn: conn} do
    event = create_event!()
    conn = get(conn, ~p"/admin/events/#{event.id}/course-setup")
    assert redirected_to(conn) == "/admin/sign-in"
  end

  test "LiveView persists exact tee rating facts from the form", %{conn: conn} do
    require Ash.Query
    event = create_event!()
    admin = create_event_admin!(event)
    conn = authenticate(conn, admin.email)

    {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/course-setup")

    render_submit(
      element(view, "#course-create-form"),
      %{"course" => %{"name" => "Persist Test", "location" => "ZA"}}
    )

    [[course_id_raw]] =
      Repo.query!("SELECT id::text FROM courses WHERE name = 'Persist Test' LIMIT 1").rows

    course_id = Ecto.UUID.cast!(course_id_raw)
    render_change(element(view, "#course-select-form"), %{"course_id" => course_id_raw})

    holes =
      for n <- 1..18 do
        render_submit(element(view, "#course-hole-form"), %{
          "hole" => %{"hole_number" => to_string(n)}
        })

        [[hole_id]] =
          Repo.query!(
            "SELECT id::text FROM course_holes WHERE course_id = $1::uuid AND hole_number = $2",
            [Ecto.UUID.dump!(course_id), n]
          ).rows

        %{hole_number: n, id: Ecto.UUID.cast!(hole_id)}
      end

    render_submit(element(view, "#tee-set-form"), %{"tee_set" => %{"name" => "Competition"}})

    [[tee_set_id]] =
      Repo.query!(
        "SELECT id::text FROM tee_sets WHERE course_id = $1::uuid AND name = 'Competition'",
        [Ecto.UUID.dump!(course_id)]
      ).rows

    tee_set_id = Ecto.UUID.cast!(tee_set_id)

    hole_facts = %{
      1 => %{par: 5, stroke_index: 11, distance_m: 487},
      2 => %{par: 3, stroke_index: 17, distance_m: 164},
      3 => %{par: 4, stroke_index: 1, distance_m: 401}
    }

    default_stroke_indices = [2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 13, 14, 15, 16, 18]

    default_par_stroke =
      4..18
      |> Enum.zip(default_stroke_indices)
      |> Map.new(fn {n, stroke_index} ->
        {n, %{par: 4, stroke_index: stroke_index, distance_m: 350 + n}}
      end)

    all_facts = Map.merge(default_par_stroke, hole_facts)

    total_par =
      all_facts
      |> Map.values()
      |> Enum.map(& &1.par)
      |> Enum.sum()

    hole_ratings_params =
      holes
      |> Map.new(fn hole ->
        fact = Map.fetch!(all_facts, hole.hole_number)

        {to_string(hole.id),
         %{
           "par" => to_string(fact.par),
           "stroke_index" => to_string(fact.stroke_index),
           "distance_m" => to_string(fact.distance_m)
         }}
      end)

    render_submit(element(view, "#tee-profile-form"), %{
      "tee_profile" => %{
        "marker" => "Competition",
        "rating_label" => "Competition White",
        "course_rating" => "70.8",
        "slope_rating" => "127",
        "total_par" => "999",
        "hole_ratings" => hole_ratings_params
      }
    })

    profile =
      TeeRatingProfile
      |> Ash.Query.filter(tee_set_id == ^tee_set_id and rating_label == "Competition White")
      |> Ash.read_one!(authorize?: false)

    assert D.equal?(profile.course_rating, D.new("70.8"))
    assert profile.slope_rating == 127
    assert profile.total_par == total_par

    stored_by_hole =
      profile.hole_ratings
      |> Enum.map(fn rating ->
        {Ecto.UUID.cast!(rating.course_hole_id), rating}
      end)
      |> Map.new()

    for hole <- holes do
      expected = Map.fetch!(all_facts, hole.hole_number)
      stored = Map.fetch!(stored_by_hole, hole.id)

      assert stored.par == expected.par
      assert stored.stroke_index == expected.stroke_index
      assert stored.distance_m == expected.distance_m
    end
  end

  test "stale Event Admin cannot mutate catalog after assignment revocation", %{conn: conn} do
    event = create_event!()
    admin_a = create_event_admin!(event)
    admin_b = create_event_admin!(event)
    conn = authenticate(conn, admin_a.email)

    {:ok, view, _html} = live(conn, ~p"/admin/events/#{event.id}/course-setup")

    render_submit(
      element(view, "#course-create-form"),
      %{"course" => %{"name" => "Stale Guard", "location" => "ZA"}}
    )

    [[course_id]] =
      Repo.query!("SELECT id::text FROM courses WHERE name = 'Stale Guard' LIMIT 1").rows

    render_change(element(view, "#course-select-form"), %{"course_id" => course_id})

    holes_before =
      Repo.one!(
        from(h in CourseHole,
          where: h.course_id == ^Ecto.UUID.cast!(course_id),
          select: count(h.id)
        )
      )

    {:ok, _} =
      Accounts.revoke_event_staff_role(
        active_assignment(event, admin_a),
        actor: admin_b
      )

    render_submit(element(view, "#course-hole-form"), %{"hole" => %{"hole_number" => "99"}})

    holes_after =
      Repo.one!(
        from(h in CourseHole,
          where: h.course_id == ^Ecto.UUID.cast!(course_id),
          select: count(h.id)
        )
      )

    assert holes_after == holes_before
  end

  test "a copied scorecard is an independent draft, validates indexes and cannot replace its source",
       %{conn: conn} do
    event = create_event!()
    admin = create_event_admin!(event)

    {:ok, view, _} =
      live(authenticate(conn, admin.email), ~p"/admin/events/#{event.id}/course-setup")

    render_submit(element(view, "#course-create-form"), %{
      "course" => %{"name" => "Copy Links", "location" => "ZA"}
    })

    holes =
      Repo.all(
        from h in CourseHole,
          join: c in GolfScoring.GolfCatalog.Course,
          on: c.id == h.course_id,
          where: c.name == "Copy Links",
          order_by: h.hole_number
      )

    [first, second | _] = holes

    rows =
      Map.new(holes, fn h ->
        {h.id, %{"par" => "4", "stroke_index" => to_string(h.hole_number), "distance_m" => "350"}}
      end)

    card = %{
      "marker" => "White",
      "rating_label" => "Men’s",
      "course_rating" => "71.2",
      "slope_rating" => "121",
      "hole_ratings" => rows
    }

    save = fn params ->
      render_submit(element(view, "#tee-profile-form"), %{"tee_profile" => params})
    end

    save.(card)

    profiles =
      from p in TeeRatingProfile,
        join: tee in GolfScoring.GolfCatalog.TeeSet,
        on: tee.id == p.tee_set_id,
        where: tee.course_id == ^first.course_id

    source = Repo.get_by!(profiles, rating_label: "Men’s")
    render_click(element(view, "#copy-women"))
    assert has_element?(view, "#copy-notice", "Men’s")
    assert has_element?(view, "#card-hole-1 option[selected][value='4']")
    assert has_element?(view, "#card-hole-1 input[value='350']")
    assert has_element?(view, "input[name='tee_profile[course_rating]'][value='71.2']")
    assert has_element?(view, "input[name='tee_profile[slope_rating]'][value='121']")
    assert has_element?(view, "input[name='tee_profile[marker]'][value='White']")
    assert Repo.aggregate(profiles, :count) == 1

    changed =
      card
      |> put_in(["hole_ratings", first.id, "par"], "5")
      |> put_in(["hole_ratings", first.id, "distance_m"], "322")

    save.(changed)
    assert has_element?(view, "#scorecard-error", "already exist")

    copy =
      changed
      |> Map.merge(%{
        "marker" => "Red",
        "rating_label" => "Women’s",
        "slope_rating" => "119",
        "course_rating" => "72.4"
      })
      |> put_in(["hole_ratings", first.id, "stroke_index"], "2")

    save.(copy)
    assert has_element?(view, "#scorecard-error", "exactly once")
    assert has_element?(view, "#card-hole-2 select[aria-invalid=true]")
    assert has_element?(view, "#total-par", "73")
    save.(put_in(copy, ["hole_ratings", second.id, "stroke_index"], "19"))
    assert has_element?(view, "#scorecard-error", "exactly once")
    assert Repo.aggregate(profiles, :count) == 1

    valid = put_in(copy, ["hole_ratings", second.id, "stroke_index"], "1")
    save.(put_in(valid, ["hole_ratings", first.id, "plus_stroke_order"], "1"))
    assert has_element?(view, "#scorecard-error")
    refute Repo.get_by(GolfScoring.GolfCatalog.TeeSet, course_id: first.course_id, name: "Red")

    save.(put_in(valid, ["hole_ratings", first.id, "plus_stroke_order"], ""))
    target = Repo.get_by!(profiles, rating_label: "Women’s")
    refute target.tee_set_id == source.tee_set_id
    assert target.total_par == 73
    assert target.slope_rating == 119
    assert D.equal?(target.course_rating, D.new("72.4"))

    assert [%{par: 5, distance_m: 322, stroke_index: 2}, %{stroke_index: 1} | _] =
             target.hole_ratings

    save.(Map.put(valid, "slope_rating", "125"))
    assert Repo.get!(TeeRatingProfile, target.id).slope_rating == 125
    assert Repo.get!(TeeRatingProfile, source.id) == source
    render_click(element(view, "#tee-profile-list button", "Men’s"))
    assert has_element?(view, "#total-par", "72")
    save.(Map.put(card, "slope_rating", "123"))
    assert Repo.get!(TeeRatingProfile, target.id).slope_rating == 125
    assert Repo.get!(TeeRatingProfile, source.id).slope_rating == 123

    other_admin = create_event_admin!(event)

    {:ok, _} =
      Accounts.revoke_event_staff_role(active_assignment(event, admin), actor: other_admin)

    save.(Map.put(card, "slope_rating", "130"))
    assert has_element?(view, "#scorecard-error", "active event administrator")
    assert Repo.get!(TeeRatingProfile, source.id).slope_rating == 123
  end

  test "a second administrator must reload before saving over a corrected profile", %{conn: conn} do
    event = create_event!()
    admin = create_event_admin!(event)
    other = create_event_admin!(event)
    path = ~p"/admin/events/#{event.id}/course-setup"
    {:ok, first, _} = live(authenticate(conn, admin.email), path)

    render_submit(element(first, "#course-create-form"), %{
      "course" => %{"name" => "Shared Links", "location" => "ZA"}
    })

    course = Repo.get_by!(GolfScoring.GolfCatalog.Course, name: "Shared Links")

    holes =
      Repo.all(from h in CourseHole, where: h.course_id == ^course.id, order_by: h.hole_number)

    rows =
      Map.new(holes, fn h ->
        {h.id, %{"par" => "4", "stroke_index" => to_string(h.hole_number), "distance_m" => "350"}}
      end)

    card = %{
      "marker" => "White",
      "rating_label" => "Men’s",
      "course_rating" => "72.0",
      "slope_rating" => "113",
      "hole_ratings" => rows
    }

    save = fn view, params ->
      render_submit(element(view, "#tee-profile-form"), %{"tee_profile" => params})
    end

    save.(first, card)
    {:ok, second, _} = live(authenticate(conn, other.email), path)
    render_change(element(second, "#course-select-form"), %{"course_id" => course.id})
    open = fn -> render_click(element(second, "#tee-profile-list button", "Men’s")) end
    open.()
    save.(first, Map.put(card, "slope_rating", "125"))
    distance_edit = put_in(card, ["hole_ratings", hd(holes).id, "distance_m"], "365")
    save.(second, distance_edit)

    tee = Repo.get_by!(GolfScoring.GolfCatalog.TeeSet, course_id: course.id)
    read = fn -> Repo.get_by!(TeeRatingProfile, tee_set_id: tee.id) end
    assert read.().slope_rating == 125
    assert hd(read.().hole_ratings).distance_m == 350
    assert has_element?(second, "#scorecard-error", "changed")
    assert has_element?(second, "#card-hole-1 input[value='365']")
    open.()
    assert has_element?(second, "input[name='tee_profile[slope_rating]'][value='125']")
    save.(second, Map.put(distance_edit, "slope_rating", "125"))
    assert hd(read.().hole_ratings).distance_m == 365
    assert read.().slope_rating == 125
  end

  defp authenticate(conn, email) do
    {:ok, view, _html} = live(conn, "/admin/sign-in")

    form =
      form(view, @sign_in_form, %{
        "staffuser" => %{"email" => to_string(email), "password" => @password}
      })

    render_submit(form)
    follow_trigger_action(form, conn)
  end

  defp create_event! do
    Event
    |> Ash.Changeset.for_create(:create_internal, %{})
    |> Ash.create!(authorize?: false)
  end

  defp create_event_admin!(event) do
    staff = create_staff_user!()

    Repo.query!(
      "INSERT INTO event_staff_assignments (event_id, staff_user_id, role, status) VALUES ($1::uuid, $2::uuid, 'event_admin', 'active')",
      [Ecto.UUID.dump!(event.id), Ecto.UUID.dump!(staff.id)]
    )

    staff
  end

  defp create_staff_user! do
    email = "gls14-web-#{System.unique_integer([:positive])}@example.com"

    GolfScoring.Accounts.StaffUser
    |> Ash.Changeset.for_create(:provision_staff_user, %{
      email: email,
      password: @password,
      password_confirmation: @password
    })
    |> Ash.create!(authorize?: false)
  end

  defp assign_role!(actor, event, staff, role) do
    {:ok, _} =
      Accounts.assign_event_staff_role(
        %{event_id: event.id, staff_user_id: staff.id, role: role},
        actor: actor
      )
  end

  defp active_assignment(event, staff) do
    [[assignment_id]] =
      Repo.query!(
        "SELECT id::text FROM event_staff_assignments WHERE event_id = $1::uuid AND staff_user_id = $2::uuid AND role = 'event_admin' AND status = 'active'",
        [Ecto.UUID.dump!(event.id), Ecto.UUID.dump!(staff.id)]
      ).rows

    Accounts.EventStaffAssignment
    |> Ash.get!(assignment_id, authorize?: false)
  end

  defp create_system_admin! do
    staff = create_staff_user!()

    Repo.query!("UPDATE staff_users SET system_admin = TRUE WHERE id = $1::uuid", [
      Ecto.UUID.dump!(staff.id)
    ])

    staff
  end
end
