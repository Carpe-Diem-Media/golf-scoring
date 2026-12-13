defmodule GolfScoringWeb.Admin.DashboardLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.{Competition, Repo, Scoring, SideCompetitions}
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures

  describe "round opening" do
    setup %{conn: conn} do
      owner =
        Sandbox.start_owner!(Repo, shared: true, isolation: "REPEATABLE READ")

      on_exit(fn -> Sandbox.stop_owner(owner) end)
      f = Fixtures.setup_submit_fixture!(2)
      Fixtures.configure_single_group_mystery!(f)
      Fixtures.set_round_state!(f.round, :draft)
      conn = authenticate(conn, f.admin.email)
      {:ok, setup, _} = live(conn, "/admin/events/#{f.event.id}/rounds/#{f.round.id}/setup")
      render_click(element(setup, "#save-standard-track"))
      render_click(element(setup, "#save-mystery-track"))
      %{conn: conn, f: f, path: "/admin?event_id=#{f.event.id}"}
    end

    test "shows a missing role, marks ready separately and opens with locked tracks", %{
      conn: conn,
      f: f,
      path: path
    } do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#mark-event-live[disabled]")
      assert has_element?(view, "#mark-ready-#{f.round.id}[disabled]")
      assert has_element?(view, "#operations-#{f.round.id}", "Group and side blockers (1)")
      refute has_element?(view, "#open-scoring-#{f.round.id}")
      assign_verifier(f)
      render_click(element(view, "#refresh-operations"))
      render_click(view, "mark_ready", %{"round_id" => Ecto.UUID.generate()})
      assert has_element?(view, "#opening-notice", "No change made")
      assert Repo.get!(Competition.Round, f.round.id).state == :draft
      render_click(element(view, "#mark-ready-#{f.round.id}"))
      assert Repo.get!(Competition.Round, f.round.id).state == :ready
      assert has_element?(view, "#open-scoring-#{f.round.id}[disabled]")
      render_click(view, "open_scoring", %{"round_id" => f.round.id})
      assert Repo.get!(Competition.Round, f.round.id).state == :ready
      render_click(element(view, "#mark-event-live"))
      assert Repo.get!(Competition.Round, f.round.id).state == :ready
      assert Repo.get!(Competition.Event, f.event.id).state == :live
      assert has_element?(view, "#open-scoring-#{f.round.id}", "Open scoring")
      refute has_element?(view, "#mark-ready-#{f.round.id}")
      role!(f, "competition_manager", "active")
      {:ok, manager, _} = live(conn, path)
      refute has_element?(manager, "#cancel-event")
      render_click(element(manager, "#open-scoring-#{f.round.id}"))
      {:ok, reloaded, _} = live(conn, path)
      assert has_element?(reloaded, "#operations-#{f.round.id}", "Scoring open")
      refute has_element?(reloaded, "#open-scoring-#{f.round.id}")

      assert [["locked"], ["locked"]] =
               Repo.query!("SELECT configuration_state FROM scoring_tracks WHERE round_id=$1", [
                 uuid(f.round.id)
               ]).rows
    end

    test "rechecks changed settings and staff access on stale screens", %{
      conn: conn,
      f: f,
      path: path
    } do
      assign_verifier(f)
      assert {:ok, _} = Competition.mark_round_ready(f.admin, f.event.id, f.round.id)
      assert {:ok, _} = Competition.mark_event_live(f.event, actor: f.admin)
      {:ok, view, _} = live(conn, path)
      {:ok, stale, _} = live(conn, path)

      assert {:ok, _} =
               Competition.configure_round_competition(f.admin, f.event.id, f.round.id, %{
                 handicap_allowance_percent: 85
               })

      render_click(element(view, "#open-scoring-#{f.round.id}"))
      assert has_element?(view, "#open-scoring-#{f.round.id}[disabled]")
      assert has_element?(view, "#operations-#{f.round.id}", "handicaps")
      role!(f, "registration_staff", "active")
      render_click(element(stale, "#open-scoring-#{f.round.id}"))
      refute has_element?(stale, "#operations-#{f.round.id}")
      assert Repo.get!(Competition.Round, f.round.id).state == :ready
    end

    test "a legacy cancellation does not claim that its ready round was cancelled", %{
      conn: conn,
      f: f,
      path: path
    } do
      assign_verifier(f)
      {:ok, _} = Competition.mark_round_ready(f.admin, f.event.id, f.round.id)
      Repo.update!(Ecto.Changeset.change(f.event, state: :cancelled))

      {:ok, view, _} = live(conn, path)
      assert has_element?(view, "#event-cancelled", "Event cancelled")
      refute has_element?(view, "#event-cancelled", "All rounds are cancelled")
      refute has_element?(view, "#operations-#{f.round.id}")
      assert Repo.get!(Competition.Round, f.round.id).state == :ready
    end

    test "a cancelled event cannot be opened from a previously ready dashboard", %{
      conn: conn,
      f: f,
      path: path
    } do
      assign_verifier(f)
      assert {:ok, _} = Competition.mark_round_ready(f.admin, f.event.id, f.round.id)
      {:ok, view, _} = live(conn, path)
      assert {:ok, _} = Competition.cancel_event(f.event, actor: f.admin)
      render_click(element(view, "#mark-event-live"))
      assert Repo.get!(Competition.Event, f.event.id).state == :cancelled

      assert {:error, :event_unavailable} =
               Competition.open_round(f.admin, f.event.id, f.round.id)

      assert Repo.get!(Competition.Round, f.round.id).state == :cancelled
      refute has_element?(view, "#operations-#{f.round.id}")
    end
  end

  defp assign_verifier(f) do
    assert {:ok, _} =
             Competition.assign_designated_verifier(
               f.admin,
               f.event.id,
               f.round.id,
               f.group.id,
               List.last(f.entries).id
             )
  end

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

  test "cancelling the entire event preserves scores and withdraws finalized results", %{
    conn: conn
  } do
    f = sandbox_fixture!(:both, isolation: "REPEATABLE READ")
    closed = ready_round!(f)
    {:ok, final} = Competition.finalize_round(closed, actor: f.admin)
    conn = authenticate(conn, f.admin.email)
    path = "/admin?event_id=#{f.event.id}"
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#cancel-event[data-confirm]")
    Phoenix.PubSub.subscribe(GolfScoring.PubSub, "round:#{final.id}")

    scores = fn ->
      Repo.query!("SELECT * FROM hole_results WHERE round_id=$1 ORDER BY id", [
        Ecto.UUID.dump!(final.id)
      ]).rows
    end

    before = scores.()
    assert before != []
    render_click(element(view, "#cancel-event"))
    assert_receive {:round_standings_changed, %{round_id: id}}
    assert id == final.id
    assert Repo.get!(Competition.Round, id).state == :cancelled
    assert scores.() == before
    assert {:error, _} = Competition.reopen_round(final, "Correction", actor: f.admin)
    {:ok, reloaded, _} = live(conn, path)

    for dashboard <- [view, reloaded] do
      assert has_element?(dashboard, "#event-cancelled", "Event cancelled")
      refute has_element?(dashboard, "#cancel-event")
      refute has_element?(dashboard, "#operations-#{id}")
    end
  end

  test "only finalized results allow completion and a stale tab cannot reopen them", %{conn: conn} do
    f = sandbox_fixture!(:both, isolation: "REPEATABLE READ")
    closed = ready_round!(f)
    conn = authenticate(conn, f.admin.email)
    path = "/admin?event_id=#{f.event.id}"
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#complete-event[disabled]")
    {:ok, final} = Competition.finalize_round(closed, actor: f.admin)
    render_click(element(view, "#refresh-operations"))
    {:ok, reopened} = Competition.reopen_round(final, "Review the card", actor: f.admin)
    render_click(element(view, "#complete-event"))
    assert has_element?(view, "#complete-event[disabled]")
    assert Repo.get!(Competition.Event, f.event.id).state == :live
    {:ok, _} = Competition.finalize_round(reopened, actor: f.admin)
    render_click(element(view, "#refresh-operations"))
    finalization = "/admin/events/#{f.event.id}/rounds/#{f.round.id}/finalization"
    {:ok, stale, _} = live(conn, finalization)
    assert has_element?(stale, "#reopen-round")
    render_click(element(view, "#complete-event"))
    {:ok, reloaded, _} = live(conn, path)
    assert has_element?(reloaded, "#event-operations nav", "Completed")
    refute has_element?(reloaded, "#complete-event")
    refute has_element?(reloaded, "#cancel-event")
    stale |> form("#reopen-round", round: %{reason: "Correction"}) |> render_submit()
    refute has_element?(stale, "#reopen-round")
    assert Repo.get!(Competition.Round, f.round.id).state == :finalized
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
