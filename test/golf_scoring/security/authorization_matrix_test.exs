defmodule GolfScoring.Security.AuthorizationMatrixTest do
  use ExUnit.Case, async: false
  import GolfScoringWeb.StandingsFixtures
  alias GolfScoring.{Accounts, Competition, Repo, Scoring}
  alias GolfScoring.Competition.GroupRoleAssignment
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures

  test "system administration and an assignment elsewhere do not grant event authority" do
    f = sandbox_fixture!(:standard)
    other = Fixtures.setup_submit_fixture!(2)

    Repo.query!("UPDATE staff_users SET system_admin = true WHERE id = $1", [uuid(other.admin.id)])

    system = Repo.get!(Accounts.StaffUser, other.admin.id)
    assert system.system_admin
    entry = hd(f.entries)
    assert is_nil(Competition.Registration.load(system, f.event.id, f.round.id))

    assert {:error, :forbidden} =
             Accounts.issue_player_access(system, f.event.id, entry.player_id)

    assert {:error, :player_not_in_event} =
             Accounts.issue_player_access(system, other.event.id, entry.player_id)

    refute Repo.get_by(Accounts.PlayerAccessGrant, player_id: entry.player_id)
  end

  test "desk staff cannot change Mystery rules or finalize a prepared round" do
    %{fixture: f} = setup_fixture(:both)
    closed = ready_round!(f)
    role!(f, "registration_staff", "active")

    assert {:error, :forbidden} =
             Competition.configure_mystery_hole_rule(
               f.admin,
               f.event.id,
               f.round.id,
               f.mystery.id,
               f.start_hole.id,
               :best
             )

    assert {:error, _} = Competition.finalize_round(closed, actor: f.admin)
    assert Repo.get!(Competition.Round, f.round.id).state == :scoring_closed
    role!(f, "event_admin", "active")
    assert {:ok, _} = Competition.finalize_round(closed, actor: f.admin)
  end

  test "scoring support cannot silently correct a recorded score" do
    %{fixture: f} = setup_fixture(:both)
    submit(f, f.group, f.entries, f.start_hole, 0)

    [[id] | _] =
      Repo.query!("SELECT id::text FROM hole_results WHERE round_id=$1", [uuid(f.round.id)]).rows

    role!(f, "scoring_support", "active")

    assert {:error, :forbidden_or_invalid_scope} =
             Scoring.correct_hole_result(f.admin, f.event.id, f.round.id, %{
               hole_result_id: id,
               expected_revision: 1,
               new_gross_strokes: 6,
               reason: "Check signed card"
             })

    assert Repo.get!(Scoring.HoleResult, id).revision == 1
  end

  test "desk staff issue access, scoring support cannot revoke it and managers can" do
    f = sandbox_fixture!(:standard)
    player = hd(f.entries).player_id
    role!(f, "registration_staff", "active")
    {:ok, %{grant: grant}} = Accounts.issue_player_access(f.admin, f.event.id, player)
    role!(f, "scoring_support", "active")
    assert {:error, :forbidden} = Accounts.revoke_player_access(f.admin, f.event.id, player)
    assert Repo.get!(Accounts.PlayerAccessGrant, grant.id).state == :active
    role!(f, "competition_manager", "active")
    assert {:ok, %{state: :revoked}} = Accounts.revoke_player_access(f.admin, f.event.id, player)
  end

  test "the server binds submission and verification to the current player, role and result" do
    %{fixture: f} = setup_fixture(:group_support)
    [scorer, verifier, _] = f.entries
    Fixtures.set_round_state!(f.round, :draft)

    {:ok, assignment} =
      Competition.assign_designated_verifier(
        f.admin,
        f.event.id,
        f.round.id,
        f.group.id,
        verifier.id
      )

    Fixtures.set_round_state!(f.round, :scoring_open)
    primary = Repo.get_by!(GroupRoleAssignment, round_entry_id: scorer.id, role: :primary_scorer)

    [scoring, checking, ordinary] =
      Enum.map(f.entries, fn entry ->
        {:ok, %{grant: grant}} =
          Accounts.issue_player_access(f.admin, f.event.id, entry.player_id)

        grant
      end)

    command = %{
      client_submission_id: Ecto.UUID.generate(),
      playing_group_id: f.group.id,
      role_assignment_version: primary.assignment_version,
      round_hole_id: f.start_hole.id,
      expected_group_score_revision: 0,
      captured_at: DateTime.utc_now(),
      results:
        Enum.map(f.entries, &%{round_entry_id: &1.id, outcome: :holed_out, gross_strokes: 4})
    }

    for grant <- [ordinary, checking] do
      assert {:error, :not_primary_scorer} =
               Scoring.submit_group_hole(grant, f.event.id, f.round.id, command)
    end

    assert {:ok, _} = Scoring.submit_group_hole(scoring, f.event.id, f.round.id, command)

    verify = %{
      playing_group_id: f.group.id,
      hole_result_id: result_id(scorer),
      hole_result_revision: 1,
      role_assignment_id: assignment.id,
      role_assignment_version: assignment.assignment_version
    }

    assert {:error, :ineligible_verifier} =
             Scoring.verify_hole_result(ordinary, f.event.id, f.round.id, verify)

    self_check = %{verify | hole_result_id: result_id(verifier)}

    assert {:error, :ineligible_verifier} =
             Scoring.verify_hole_result(checking, f.event.id, f.round.id, self_check)

    assert {:ok, _} = Scoring.verify_hole_result(checking, f.event.id, f.round.id, verify)
  end

  defp result_id(entry) do
    [[id]] =
      Repo.query!(
        "SELECT h.id::text FROM hole_results h JOIN scorecards s ON h.scorecard_id=s.id WHERE s.round_entry_id=$1",
        [uuid(entry.id)]
      ).rows

    id
  end
end
