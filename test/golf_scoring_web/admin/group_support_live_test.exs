defmodule GolfScoringWeb.Admin.GroupSupportLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias GolfScoring.{Accounts, Competition, Repo, Scoring}
  alias GolfScoring.Competition.GroupRoleAssignment
  alias GolfScoring.Competition.Services.AssignPlayingGroupStart
  alias GolfScoring.Competition.Services.OpenRound
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures
  alias GolfScoringWeb.StandingsFixtures, as: Staff

  setup %{conn: conn} = context do
    f = Staff.sandbox_fixture!(Map.get(context, :mode, :group_support))
    %{conn: Staff.authenticate(conn, f.admin.email), f: f}
  end

  @tag mode: :both
  test "managers fill both roles in each group without replacing a stale holder", %{
    conn: conn,
    f: f
  } do
    round = Fixtures.set_round_state!(f.round, :draft)
    groups = [{f.group, f.entries}, {f.group_b, f.entries_b}]

    for {group, _} <- groups do
      assert {:ok, _} =
               Competition.revoke_primary_scorer(
                 f.admin,
                 f.event.id,
                 round.id,
                 group.id,
                 "Prepare assignments"
               )
    end

    before = Map.get(OpenRound.opening_counts(round), :groups, 0)
    assert before >= 4
    Staff.role!(f, "competition_manager", "active")

    for {group, [scorer, verifier]} <- groups do
      current = %{f | group: group}
      {:ok, view, _} = live(conn, path(current))
      {:ok, stale, _} = live(conn, path(current))
      refute has_element?(view, "[phx-submit=handover]")

      outsider = if group == f.group, do: hd(f.entries_b), else: hd(f.entries)

      assert render_submit(view, "assign_role", %{
               "role" => "primary_scorer",
               "entry_id" => outsider.id
             }) =~ "No change"

      assert view |> form("#assign-primary_scorer", entry_id: scorer.id) |> render_submit() =~
               "Role assigned"

      assert stale |> form("#assign-primary_scorer", entry_id: verifier.id) |> render_submit() =~
               "No change"

      refute has_element?(view, "#assign-designated_verifier option[value='#{scorer.id}']")

      assert view |> form("#assign-designated_verifier", entry_id: verifier.id) |> render_submit() =~
               "Role assigned"

      assert active(current, :primary_scorer).round_entry_id == scorer.id
      assert active(current, :designated_verifier).round_entry_id == verifier.id
    end

    assert Map.get(OpenRound.opening_counts(round), :groups, 0) == before - 4
  end

  test "support cannot fill initial roles and a revoked manager cannot submit", %{
    conn: conn,
    f: f
  } do
    {:ok, open, _} = live(conn, path(f))
    refute has_element?(open, "#assign-designated_verifier")
    Fixtures.set_round_state!(f.round, :draft)
    {:ok, manager, _} = live(conn, path(f))
    Staff.role!(f, "scoring_support", "active")
    {:ok, support, _} = live(conn, path(f))
    refute has_element?(support, "#assign-designated_verifier")

    assert manager
           |> form("#assign-designated_verifier", entry_id: List.last(f.entries).id)
           |> render_submit() =~ "No change"

    refute Repo.get_by(GroupRoleAssignment,
             playing_group_id: f.group.id,
             role: :designated_verifier
           )
  end

  test "shows only the selected group's start, roles and accepted progress", %{conn: conn, f: f} do
    Staff.submit(f, f.group, f.entries, hd(f.route), 0)
    [result | _] = results(f)

    {:ok, _} =
      Scoring.query_hole_result(f.admin, f.event.id, f.round.id, %{
        hole_result_id: result.id,
        expected_revision: 1,
        reason: "Check signed card"
      })

    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#blockers", "Awaiting verification: 3 · Unresolved queries: 1")
    assert has_element?(view, "#group-start", "1A")
    assert has_element?(view, "#last-receipt", "Hole 1 · revision 1")
    assert has_element?(view, "#primary_scorer", "Version 1")
    assert has_element?(view, "#designated_verifier", "Unassigned")
  end

  test "support can hand over scoring without changing results, and queued authority expires", %{
    conn: conn,
    f: f
  } do
    [old, replacement, _] = f.entries
    {:ok, %{grant: grant}} = Accounts.issue_player_access(f.admin, f.event.id, old.player_id)
    Staff.submit(f, f.group, f.entries, hd(f.route), 0)
    before = results(f)
    Staff.role!(f, "scoring_support", "active")
    {:ok, view, _} = live(conn, path(f))
    assert handover(view, :primary_scorer, replacement) =~ "Role handed over"
    assert has_element?(view, "#primary_scorer", "Version 2")
    assert active(f, :primary_scorer).round_entry_id == replacement.id

    queued = %{
      client_submission_id: Ecto.UUID.generate(),
      playing_group_id: f.group.id,
      round_hole_id: Enum.at(f.route, 1).id,
      expected_group_score_revision: 1,
      role_assignment_version: 1,
      captured_at: DateTime.utc_now(),
      results:
        Enum.map(f.entries, &%{round_entry_id: &1.id, outcome: :holed_out, gross_strokes: 4})
    }

    assert {:error, :stale_role_assignment} =
             Scoring.submit_group_hole(grant, f.event.id, f.round.id, queued)

    render_click(view, "edit_score", %{"gross_strokes" => 1})
    assert results(f) == before
  end

  test "a stale operator cannot overwrite a newer handover", %{conn: conn, f: f} do
    [_, successor, other] = f.entries
    {:ok, view, _} = live(conn, path(f))

    {:ok, _} =
      Competition.handover_primary_scorer(
        f.admin,
        f.event.id,
        f.round.id,
        f.group.id,
        successor.id
      )

    assert handover(view, :primary_scorer, other) =~ "The role changed"
    assert active(f, :primary_scorer).round_entry_id == successor.id
  end

  test "competition manager hands over verification independently", %{conn: conn, f: f} do
    [scorer, verifier, other] = f.entries
    Fixtures.set_round_state!(f.round, :draft)

    {:ok, _} =
      Competition.assign_designated_verifier(
        f.admin,
        f.event.id,
        f.round.id,
        f.group.id,
        verifier.id
      )

    Fixtures.set_round_state!(f.round, :scoring_open)
    Staff.role!(f, "competition_manager", "active")
    {:ok, view, _} = live(conn, path(f))
    assert handover(view, :designated_verifier, other) =~ "Role handed over"
    assert active(f, :designated_verifier).round_entry_id == other.id
    assert active(f, :primary_scorer).round_entry_id == scorer.id
  end

  @tag mode: :both
  test "group links stay scoped and forged replacements cannot cross groups", %{conn: conn, f: f} do
    other = hd(f.entries_b)
    {:ok, list, _} = live(conn, "/admin/events/#{f.event.id}/rounds/#{f.round.id}/group-support")
    assert has_element?(list, "a[href='#{path(f)}']", "1A")
    {:ok, view, html} = live(conn, path(f))
    refute html =~ other.id
    refute html =~ f.rule.id
    refute html =~ Repo.get!(Competition.Player, other.player_id).surname
    current = active(f, :primary_scorer)

    render_submit(view, "handover", %{
      "assignment" => current.id,
      "replacement" => other.id,
      "group_id" => f.group_b.id
    })

    assert active(f, :primary_scorer).id == current.id
    {:ok, _, denied} = live(conn, String.replace(path(f), f.event.id, Ecto.UUID.generate()))
    assert denied =~ "Group support is unavailable"
  end

  test "registration staff and revoked operators cannot read or change roles", %{conn: conn, f: f} do
    {:ok, view, _} = live(conn, path(f))
    Staff.role!(f, "event_admin", "revoked")
    assert handover(view, :primary_scorer, List.last(f.entries)) =~ "Group support is unavailable"
    refute has_element?(view, "#primary_scorer")
    assert active(f, :primary_scorer).assignment_version == 1
    Staff.role!(f, "registration_staff", "active")
    {:ok, _, html} = live(conn, path(f))
    assert html =~ "Group support is unavailable"
  end

  defp handover(view, role, entry),
    do: view |> form("##{role} form", replacement: entry.id) |> render_submit()

  for role <- [:primary_scorer, :designated_verifier] do
    @tag vacancy: role
    test "group support fills a withdrawn #{role} once and records the actor", %{
      conn: conn,
      f: f,
      vacancy: role
    } do
      withdraw_holder(f, role)
      replacement = List.last(f.entries)
      selector = "#fill-#{role}"
      {:ok, view, _} = live(conn, path(f))
      {:ok, stale, _} = live(conn, path(f))
      assert has_element?(view, "#{selector} option[value='#{replacement.id}']")

      for entry <- Enum.take(f.entries, 2),
          do: refute(has_element?(view, "#{selector} option[value='#{entry.id}']"))

      assert view |> form(selector, entry_id: replacement.id) |> render_submit() =~
               "Vacancy filled"

      refute has_element?(view, selector)
      assert active(f, role).round_entry_id == replacement.id
      assert stale |> form(selector, entry_id: replacement.id) |> render_submit() =~ "No change"

      assert Repo.query!(
               "SELECT actor_staff_user_id::text FROM audit_events WHERE action = 'fill_group_role_vacancy' AND target_id = $1::uuid",
               [Staff.uuid(f.group.id)]
             ).rows == [[f.admin.id]]
    end
  end

  test "revoked staff cannot fill a vacancy from an open form", %{conn: conn, f: f} do
    withdraw_holder(f, :primary_scorer)
    {:ok, view, _} = live(conn, path(f))
    Staff.role!(f, "event_admin", "revoked")

    assert view
           |> form("#fill-primary_scorer", entry_id: List.last(f.entries).id)
           |> render_submit() =~ "Group support is unavailable"

    refute Repo.get_by(GroupRoleAssignment,
             playing_group_id: f.group.id,
             role: :primary_scorer,
             state: :active
           )
  end

  @tag mode: :four_players
  test "an old form cannot fill a second vacancy in the same role", %{conn: conn, f: f} do
    [_, _, replacement, last] = f.entries
    withdraw_holder(f, :primary_scorer)
    {:ok, stale, _} = live(conn, path(f))

    {:ok, _} =
      Competition.fill_group_role_vacancy(
        f.admin,
        f.event.id,
        f.round.id,
        f.group.id,
        replacement.id,
        :primary_scorer
      )

    withdraw(f, replacement)

    assert stale |> form("#fill-primary_scorer", entry_id: last.id) |> render_submit() =~
             "No change"

    refute Repo.get_by(GroupRoleAssignment,
             playing_group_id: f.group.id,
             role: :primary_scorer,
             state: :active
           )

    assert Repo.query!(
             "SELECT count(*) FROM audit_events WHERE action = 'fill_group_role_vacancy' AND target_id = $1::uuid",
             [Staff.uuid(f.group.id)]
           ).rows == [[1]]

    assert stale |> form("#fill-primary_scorer", entry_id: last.id) |> render_submit() =~
             "Vacancy filled"
  end

  test "a manager witnesses the next tee and accepts an audited withdrawal", %{conn: conn, f: f} do
    {:ok, before_play, _} = live(conn, path(f))
    refute has_element?(before_play, "#observe-withdrawal")
    start_play(f)
    Staff.role!(f, "competition_manager", "active")
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#observe-withdrawal", "hole 2")
    scorer = hd(f.entries)
    observe(view, scorer)
    assert has_element?(view, "#withdrawal", "Second tee")
    assert Repo.get!(Competition.RoundEntry, scorer.id).participation_status == :active
    assert view |> form("#confirm-withdrawal") |> render_submit() =~ "Withdrawal recorded"
    assert has_element?(view, "#fill-primary_scorer")
    refute has_element?(view, "#observe-withdrawal option[value='#{scorer.id}']")
    assert Repo.get!(Competition.RoundEntry, scorer.id).participation_status == :withdrawn

    assert [[actor, "Left the course", attestation]] =
             Repo.query!(
               "SELECT actor_staff_user_id::text, reason, context->'attestation' FROM audit_events WHERE action = 'accept_round_entry_withdrawal' AND context->>'round_entry_id' = $1",
               [scorer.id]
             ).rows

    assert actor == f.admin.id
    assert attestation["observation_location"] == "Second tee"
    assert attestation["effective_round_hole_id"] == Enum.at(f.route, 1).id
    assert attestation["confirms_unplayed"]
  end

  test "a shotgun start on 18 wraps to hole 1 and cancellation discards the observation", %{
    conn: conn,
    f: f
  } do
    Fixtures.set_round_state!(f.round, :draft)
    last = List.last(f.route)

    {:ok, _} =
      AssignPlayingGroupStart.run(
        f.admin,
        f.event.id,
        f.round.id,
        f.group.id,
        last.id,
        1
      )

    start_play(%{f | start_hole: last})
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#observe-withdrawal", "hole 1.")

    view
    |> form("#observe-withdrawal",
      entry_id: hd(f.entries).id,
      location: "First tee",
      reason: "Left the course"
    )
    |> render_submit()

    view |> element("#witness-withdrawal") |> render_click()
    view |> element("#confirm-withdrawal button", "Cancel") |> render_click()
    refute has_element?(view, "#confirm-withdrawal")
    assert Repo.get!(Competition.RoundEntry, hd(f.entries).id).participation_status == :active
  end

  test "a new score invalidates the observation instead of advancing the withdrawal", %{
    conn: conn,
    f: f
  } do
    start_play(f)
    {:ok, view, _} = live(conn, path(f))
    scorer = hd(f.entries)
    observe(view, scorer)
    Staff.submit(f, f.group, f.entries, Enum.at(f.route, 1), 1)
    assert view |> form("#confirm-withdrawal") |> render_submit() =~ "Withdrawal not recorded"
    assert has_element?(view, "#observe-withdrawal", "hole 3")
    assert Repo.get!(Competition.RoundEntry, scorer.id).participation_status == :active
  end

  test "staff need a direct observation and current authority to withdraw a player", %{
    conn: conn,
    f: f
  } do
    start_play(f)
    {:ok, view, _} = live(conn, path(f))
    scorer = hd(f.entries)

    view
    |> form("#observe-withdrawal",
      entry_id: scorer.id,
      location: "Second tee",
      reason: "Left the course"
    )
    |> render_submit()

    refute has_element?(view, "#confirm-withdrawal")
    refute has_element?(view, "#withdrawal input[type=checkbox]")
    assert has_element?(view, "#witness-withdrawal", "I see nobody has started")
    view |> element("#witness-withdrawal") |> render_click()
    refute has_element?(view, "#witness-withdrawal")
    Staff.role!(f, "scoring_support", "active")
    assert view |> form("#confirm-withdrawal") |> render_submit() =~ "Withdrawal not recorded"
    refute has_element?(view, "#observe-withdrawal")
    assert Repo.get!(Competition.RoundEntry, scorer.id).participation_status == :active
  end

  test "a manager recovers a paper card in order and a stale tab cannot duplicate a hole", %{
    conn: conn,
    f: f
  } do
    Repo.update!(Ecto.Changeset.change(f.event, state: :live))
    Staff.role!(f, "competition_manager", "active")
    {:ok, view, _} = live(conn, path(f))
    {:ok, stale, _} = live(conn, path(f))

    expected =
      for {hole, number} <- Enum.with_index(f.route, 1), into: %{} do
        assert has_element?(view, "#paper-recovery", "Hole #{number}")
        # A new input identity keeps LiveView from reusing the previous hole's strokes.
        assert has_element?(view, "#strokes-#{hole.id}-#{hd(f.entries).id}")
        params = paper_params(f, number)
        assert view |> form("#paper-recovery", params) |> render_submit() =~ "Paper scores saved"

        if number == 1 do
          assert stale |> form("#paper-recovery", params) |> render_submit() =~
                   "Paper scores not saved"

          assert length(results(f)) == length(f.entries)
          receipt = Repo.get_by!(Scoring.HoleSubmission, playing_group_id: f.group.id)
          assert receipt.source == "paper_recovery"
          assert receipt.submitted_by_staff_user_id == f.admin.id

          audit =
            Repo.get_by!(GolfScoring.Audit.AuditEvent,
              target_id: receipt.id,
              action: "submit_group_hole"
            )

          assert audit.reason == "Device failed"
          assert audit.actor_staff_user_id == f.admin.id
        end

        {hole.id,
         Map.new(params.scores, fn {id, score} -> {id, String.to_integer(score.strokes)} end)}
      end

    {:ok, reloaded, _} = live(conn, path(f))
    refute has_element?(reloaded, "#paper-recovery")
    assert has_element?(reloaded, "#last-receipt", "revision 18")
    import Ecto.Query

    card =
      Repo.all(
        from h in Scoring.HoleResult,
          join: c in Scoring.Scorecard,
          on: c.id == h.scorecard_id,
          where: h.round_id == ^f.round.id,
          select: {h.round_hole_id, c.round_entry_id, h.gross_strokes}
      )

    assert Enum.group_by(card, &elem(&1, 0), &{elem(&1, 1), elem(&1, 2)})
           |> Map.new(fn {hole, rows} -> {hole, Map.new(rows)} end) == expected
  end

  test "paper recovery checks the reason, pickup and current authority", %{conn: conn, f: f} do
    Repo.update!(Ecto.Changeset.change(f.event, state: :live))
    {:ok, view, _} = live(conn, path(f))
    params = paper_params(f, 1)

    assert view |> form("#paper-recovery", %{params | reason: " "}) |> render_submit() =~
             "Paper scores not saved"

    assert results(f) == []
    pickup = put_in(params, [:scores, hd(f.entries).id], %{outcome: "picked_up", strokes: "8"})
    assert view |> form("#paper-recovery", pickup) |> render_submit() =~ "Paper scores saved"
    assert Enum.count(results(f), &(&1.outcome == :picked_up and is_nil(&1.gross_strokes))) == 1
    Staff.role!(f, "scoring_support", "active")
    assert view |> form("#paper-recovery", params) |> render_submit() =~ "Paper scores not saved"
    refute has_element?(view, "#paper-recovery")
    assert length(results(f)) == length(f.entries)
  end

  defp paper_params(f, number) do
    scores =
      for {entry, index} <- Enum.with_index(f.entries), into: %{} do
        {entry.id, %{outcome: "holed_out", strokes: to_string(3 + rem(number + index, 4))}}
      end

    %{reason: "Device failed", scores: scores}
  end

  defp observe(view, entry) do
    view
    |> form("#observe-withdrawal",
      entry_id: entry.id,
      reason: "Left the course",
      location: "Second tee"
    )
    |> render_submit()

    view |> element("#witness-withdrawal") |> render_click()
  end

  defp withdraw_holder(f, role) do
    start_play(f)
    withdraw(f, Enum.at(f.entries, if(role == :primary_scorer, do: 0, else: 1)))
  end

  defp start_play(f) do
    verifier = Enum.at(f.entries, 1)
    Fixtures.set_round_state!(f.round, :draft)

    {:ok, _} =
      Competition.assign_designated_verifier(
        f.admin,
        f.event.id,
        f.round.id,
        f.group.id,
        verifier.id
      )

    Fixtures.set_round_state!(f.round, :scoring_open)
    Staff.submit(f, f.group, f.entries, f.start_hole, 0)
  end

  defp withdraw(f, holder) do
    assert {:ok, _} =
             Competition.accept_round_entry_withdrawal(
               f.admin,
               f.event.id,
               f.round.id,
               f.group.id,
               holder.id,
               %{
                 reason: "Player has left the course",
                 attestation: %{
                   observed_at: DateTime.utc_now(:microsecond),
                   method: "direct_visual",
                   observation_location: "Second tee",
                   round_id: f.round.id,
                   playing_group_id: f.group.id,
                   effective_round_hole_id: Enum.at(f.route, 1).id,
                   effective_play_index: 1,
                   confirms_unplayed?: true
                 }
               }
             )
  end

  defp active(f, role),
    do:
      Repo.get_by!(GroupRoleAssignment, playing_group_id: f.group.id, role: role, state: :active)

  defp results(f) do
    import Ecto.Query
    Repo.all(from h in Scoring.HoleResult, where: h.round_id == ^f.round.id, order_by: h.id)
  end

  defp path(f),
    do: "/admin/events/#{f.event.id}/rounds/#{f.round.id}/groups/#{f.group.id}/support"
end
