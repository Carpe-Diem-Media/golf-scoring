defmodule GolfScoringWeb.StandingsFixtures do
  @moduledoc false
  import ExUnit.Assertions, only: [assert: 1]
  import ExUnit.Callbacks, only: [on_exit: 1]
  import Phoenix.LiveViewTest
  import Phoenix.ConnTest
  @endpoint GolfScoringWeb.Endpoint
  @mix_env Mix.env()
  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Competition
  alias GolfScoring.Repo
  alias GolfScoring.Scoring
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures

  def sandbox_fixture!(mode) do
    owner = Sandbox.start_owner!(Repo, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    verify_identity!()
    fixture!(mode)
  end

  def setup_fixture(mode \\ :standard) do
    owner = Sandbox.start_owner!(Repo, shared: true, sandbox: false)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    verify_identity!()

    {:ok, f} =
      Repo.transaction(fn ->
        verify_identity!()
        fixture!(mode)
      end)

    on_exit(fn ->
      verify_identity!()

      {:ok, :ok} =
        Repo.transaction(fn ->
          delete_fixture_rows!(f)
          :ok
        end)
    end)

    %{fixture: f}
  end

  def authenticate(conn, email) do
    {:ok, view, _} = live(conn, "/admin/sign-in")

    form =
      form(view, "#staffuser-password-sign-in-with-password", %{
        "staffuser" => %{
          "email" => to_string(email),
          "password" => "GLS-34 synthetic staff passphrase 2026"
        }
      })

    render_submit(form)
    follow_trigger_action(form, conn)
  end

  def role!(f, role, status) do
    Repo.query!(
      "UPDATE event_staff_assignments SET role=$2, status=$3 WHERE event_id=$1::uuid AND staff_user_id=$4::uuid",
      [uuid(f.event.id), role, status, uuid(f.admin.id)]
    )
  end

  defp verify_identity! do
    rows = Repo.query!("SELECT current_database(), current_user").rows
    runner = Map.new(["CI", "GITHUB_ACTIONS", "GITHUB_REPOSITORY"], &{&1, System.get_env(&1)})

    case {@mix_env, rows, runner} do
      {:test, [["golf_scoring_test", "golf_scoring_test"]],
       %{"CI" => nil, "GITHUB_ACTIONS" => nil, "GITHUB_REPOSITORY" => nil}} ->
        :ok

      {:test, [["golf_scoring_test", "golf_scoring_ci"]],
       %{
         "CI" => "true",
         "GITHUB_ACTIONS" => "true",
         "GITHUB_REPOSITORY" => "Carpe-Diem-Media/golf-scoring"
       }} ->
        :ok

      _ ->
        raise "refusing writes outside the allocated test database and role"
    end
  end

  defp fixture!(mode) when mode in [:both, :two_rules] do
    f = Fixtures.setup_two_group_mystery_fixture!()
    Fixtures.set_round_state!(f.round, :draft)
    mystery = f.mystery.track

    {:ok, rule} =
      Competition.configure_mystery_hole_rule(
        f.admin,
        f.event.id,
        f.round.id,
        mystery.id,
        f.start_hole.id,
        :both
      )

    if mode == :two_rules do
      {:ok, _} =
        Competition.configure_mystery_hole_rule(
          f.admin,
          f.event.id,
          f.round.id,
          mystery.id,
          Enum.at(f.route, 1).id,
          :worst
        )
    end

    Repo.query!("UPDATE scoring_tracks SET configuration_state = 'locked' WHERE id = $1::uuid", [
      uuid(mystery.id)
    ])

    f |> Map.merge(%{rule: rule, mystery: mystery}) |> add_standard_track!()
  end

  defp fixture!(:group_support), do: Fixtures.setup_submit_fixture!(3)

  defp fixture!(:standard) do
    f = Fixtures.setup_submit_fixture!(2)
    Fixtures.set_round_state!(f.round, :draft)

    {:ok, _} =
      Competition.configure_round_competition(f.admin, f.event.id, f.round.id, %{
        solo_sides_permitted: true
      })

    sides =
      Enum.map(f.entries, fn entry ->
        {:ok, side} =
          Competition.create_competition_side(
            f.admin,
            f.event.id,
            f.round.id,
            f.competition.id,
            :solo
          )

        {:ok, _} =
          Fixtures.set_side_membership_for_fixture(
            f.admin,
            f.event.id,
            f.round.id,
            f.competition.id,
            side.id,
            [entry.id]
          )

        side
      end)

    f |> Map.put(:sides, sides) |> add_standard_track!()
  end

  defp add_standard_track!(f) do
    {:ok, track} =
      Competition.configure_scoring_track(f.admin, f.event.id, f.round.id, f.competition.id, %{
        track_type: :standard_better_ball,
        name: "Standard Better-Ball",
        is_primary: false,
        visibility_policy_identifier: "leaderboard_v1",
        aggregation_policy_identifier: "standard_better_ball_v1",
        tie_break_policy_identifier: "standard_countback_v1"
      })

    Repo.query!("UPDATE scoring_tracks SET configuration_state = 'locked' WHERE id = $1::uuid", [
      uuid(track.id)
    ])

    Fixtures.set_round_state!(f.round, :scoring_open)
    Map.put(f, :track, track)
  end

  def ready_round!(f) do
    complete_and_certify!(f)

    for [id] <-
          Repo.query!(
            "SELECT sr.id::text FROM competition_side_results sr JOIN competition_sides s ON s.id=sr.competition_side_id WHERE s.round_id=$1",
            [uuid(f.round.id)]
          ).rows do
      result = Repo.get!(Competition.CompetitionSideResult, id)

      assert {:ok, ready} =
               Competition.mark_side_ready_to_finalize(f.admin, f.event.id, f.round.id, result)

      assert {:ok, _} = Competition.finalize_side_result(f.admin, f.event.id, f.round.id, ready)
    end

    Competition.close_scoring!(f.round, actor: f.admin)
  end

  def complete_and_certify!(f) do
    for {group, entries} <- [{f.group, f.entries}, {f.group_b, f.entries_b}],
        {hole, index} <- Enum.with_index(f.route) do
      submit(f, group, entries, hole, index)
    end

    round = uuid(f.round.id)

    results =
      Repo.query!(
        """
        SELECT h.id::text, e.playing_group_id::text FROM hole_results h
        JOIN scorecards c ON c.id=h.scorecard_id JOIN round_entries e ON e.id=c.round_entry_id
        WHERE h.round_id=$1
        """,
        [round]
      ).rows

    assert length(results) == 72

    for [id, group] <- results do
      assert {:ok, _} =
               Scoring.override_hole_verification(f.admin, f.event.id, f.round.id, %{
                 hole_result_id: id,
                 playing_group_id: group,
                 hole_result_revision: 1,
                 reason: "Checked signed card"
               })
    end

    results
  end

  def submit(f, group, entries, hole, index) do
    assert {:ok, _} =
             Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, %{
               client_submission_id: Ecto.UUID.generate(),
               playing_group_id: group.id,
               round_hole_id: hole.id,
               expected_group_score_revision: index,
               captured_at: DateTime.utc_now(),
               results:
                 Enum.map(
                   entries,
                   &%{round_entry_id: &1.id, outcome: :holed_out, gross_strokes: 4}
                 )
             })
  end

  def uuid(id), do: Ecto.UUID.dump!(id)

  defp delete_fixture_rows!(f) do
    round = uuid(f.round.id)

    for {sql, params} <- [
          {"DELETE FROM side_competition_target_holes WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM side_competitions WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM round_entry_participation_rulings WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM score_queries WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM score_verifications WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM player_access_grants WHERE event_id = $1::uuid", [uuid(f.event.id)]},
          {"DELETE FROM score_revisions WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM hole_results WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM hole_submissions WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM audit_events WHERE context->>'round_id' = $1", [f.round.id]},
          {"DELETE FROM scorecards WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM competition_handicaps WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM handicap_snapshots WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM competition_side_results WHERE competition_side_id IN (SELECT id FROM competition_sides WHERE round_id = $1::uuid)",
           [round]},
          {"DELETE FROM competition_side_memberships WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM competition_sides WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM group_role_assignments WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM round_entries WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM playing_groups WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM mystery_reveals WHERE mystery_hole_rule_id IN (SELECT id FROM mystery_hole_rules WHERE round_id = $1::uuid)",
           [round]},
          {"DELETE FROM mystery_hole_rules WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM scoring_tracks WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM round_competitions WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM round_tee_hole_snapshots WHERE round_tee_profile_snapshot_id IN (SELECT id FROM round_tee_profile_snapshots WHERE round_id = $1::uuid)",
           [round]},
          {"DELETE FROM round_tee_profile_snapshots WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM round_holes WHERE round_id = $1::uuid", [round]},
          {"DELETE FROM rounds WHERE id = $1::uuid", [round]},
          {"DELETE FROM tee_rating_profiles WHERE id = $1::uuid", [uuid(f.tee_profile.id)]},
          {"DELETE FROM tee_sets WHERE id = $1::uuid", [uuid(f.tee_set.id)]},
          {"DELETE FROM course_holes WHERE course_id = $1::uuid", [uuid(f.course.id)]},
          {"DELETE FROM courses WHERE id = $1::uuid", [uuid(f.course.id)]},
          {"DELETE FROM event_staff_assignments WHERE event_id = $1::uuid", [uuid(f.event.id)]},
          {"DELETE FROM events WHERE id = $1::uuid", [uuid(f.event.id)]},
          {"DELETE FROM staff_users WHERE id = $1::uuid", [uuid(f.admin.id)]}
        ],
        do: Repo.query!(sql, params)

    for entry <- f.entries ++ Map.get(f, :entries_b, []),
        do: Repo.query!("DELETE FROM players WHERE id = $1::uuid", [uuid(entry.player_id)])
  end
end
