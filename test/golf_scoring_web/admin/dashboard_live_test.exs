defmodule GolfScoringWeb.Admin.DashboardLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures

  alias GolfScoring.{Competition, Repo, Scoring, SideCompetitions}
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures

  test "managers see round blockers and separate work areas", %{conn: conn} do
    %{fixture: f} = setup_fixture(:both)
    conn = authenticate(conn, f.admin.email)
    {:ok, view, html} = live(conn, "/admin")
    assert has_element?(view, "#operations-#{f.round.id}", "72 missing scores")
    assert has_element?(view, "#event-operations a[href$='/course-setup']")
    refute html =~ f.rule.id
    refute html =~ hd(f.entries).player_id
    assert has_element?(view, "#operations-#{f.round.id}", "Waiting for official results")

    for page <- ~w(registration group-support score-queries finalization prizegiving) do
      assert has_element?(
               view,
               "#operations-#{f.round.id} a[href='/admin/events/#{f.event.id}/rounds/#{f.round.id}/#{page}']"
             )
    end

    submit(f, f.group, f.entries, f.start_hole, 0)

    [[id] | _] =
      Repo.query!("SELECT id::text FROM hole_results WHERE round_id=$1", [uuid(f.round.id)]).rows

    assert {:ok, _} =
             Scoring.query_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: id,
               expected_revision: 1,
               reason: "Check signed card"
             })

    Repo.query!("UPDATE playing_groups SET state = 'attention_required' WHERE id = $1", [
      uuid(f.group.id)
    ])

    view |> element("#refresh-operations") |> render_click()
    assert has_element?(view, "#operations-#{f.round.id}", "70 missing scores")
    assert has_element?(view, "#operations-#{f.round.id}", "1 unresolved")
    assert has_element?(view, "#operations-#{f.round.id}", "Groups needing attention (1)")

    Repo.query!("UPDATE playing_groups SET state = 'playing' WHERE id = $1", [uuid(f.group.id)])
    view |> element("#refresh-operations") |> render_click()
    refute has_element?(view, "#operations-#{f.round.id}", "Groups needing attention")
    assert has_element?(view, "#operations-#{f.round.id}", "1 unresolved")
  end

  test "a manager with no rounds sees only the available event actions", %{conn: conn} do
    f = sandbox_fixture!(:standard)
    event = Fixtures.create_event!()

    Repo.query!(
      "INSERT INTO event_staff_assignments (event_id, staff_user_id, role, status) VALUES ($1, $2, 'competition_manager', 'active')",
      [uuid(event.id), uuid(f.admin.id)]
    )

    conn = authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, "/admin?event_id=#{event.id}")
    assert has_element?(view, "#event-operations", "No rounds have been added")
    assert has_element?(view, "a[href='/admin/events/#{event.id}/messages']")
    refute has_element?(view, "a[href$='/course-setup']")
    refute has_element?(view, "#create-round")

    assert render_submit(view, "create_round", %{
             "event_id" => event.id,
             "course_id" => f.round.course_id
           }) =~ "Could not create"

    refute Repo.get_by(Competition.Round, event_id: event.id)
    refute has_element?(view, "#operations-#{f.round.id}")
  end

  test "only current managers can select and refresh an event", %{conn: conn} do
    %{fixture: f} = setup_fixture(:both)
    role!(f, "competition_manager", "active")
    conn = authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, "/admin?event_id=#{Ecto.UUID.generate()}")
    assert has_element?(view, "#event-operations [role=alert]")
    refute has_element?(view, "#operations-#{f.round.id}")
    view |> element("#event-operations a[href$='#{f.event.id}']") |> render_click()
    assert has_element?(view, "#operations-#{f.round.id}")

    refute has_element?(view, "a[href$='/course-setup']")
    assert has_element?(view, "#event-operations a[href$='/messages']")

    for {role, status} <- [
          {"competition_manager", "revoked"},
          {"registration_staff", "active"},
          {"scoring_support", "active"}
        ] do
      role!(f, role, status)
      render_click(view, "refresh", %{})
      refute render(view) =~ f.event.id
      refute render(view) =~ f.round.id
    end
  end

  test "opening checks link to setup and groups and count required boards", %{conn: conn} do
    %{fixture: f} = setup_fixture(:standard)
    Fixtures.set_round_state!(f.round, :draft)

    {:ok, _} =
      SideCompetitions.create_side_competition(f.admin, f.event.id, f.round.id, %{
        type: :closest_to_pin,
        round_hole_ids: [f.start_hole.id],
        prizegiving_required: true
      })

    conn = authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, "/admin")
    area = "#operations-#{f.round.id}"
    assert has_element?(view, area <> " a[href$='/setup']")
    assert has_element?(view, area <> " a[href$='/groups']")
    assert has_element?(view, area, "Required prizes pending (1)")
    assert has_element?(view, area, "2 awaiting check-in")
    assert has_element?(view, area, "Score counts unavailable")
    refute has_element?(view, area, "Setup blockers (0)")
    {:ok, _} = Competition.check_in_round_entry(hd(f.entries), actor: f.admin)
    render_click(view, "refresh", %{})
    assert has_element?(view, area, "1 checked in")
  end

  test "official results clear the finalization and prizegiving gates", %{conn: conn} do
    %{fixture: f} = setup_fixture(:both)
    closed = ready_round!(f)
    {:ok, _} = Competition.finalize_round(closed, actor: f.admin)
    conn = authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, "/admin")
    assert has_element?(view, "#operations-#{f.round.id}", "Blockers in total (0)")
    assert has_element?(view, "#operations-#{f.round.id}", "Results official")
  end
end
