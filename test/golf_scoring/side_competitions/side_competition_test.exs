defmodule GolfScoring.SideCompetitions.SideCompetitionTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  import GolfScoring.SideCompetitions
  alias GolfScoring.Audit.AuditEvent
  alias GolfScoring.Competition.{CompetitionCategory, RoundEntryCategoryMembership}
  alias GolfScoring.Competition.Services.ConfigureRoundLayout
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.HoleResult
  alias GolfScoring.Scoring.Services.LoadStandardStandings
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures
  alias GolfScoring.SideCompetitions.{SideCompetition, SideCompetitionResult, TargetHole}
  alias GolfScoringWeb.StandingsFixtures, as: Standings

  setup context do
    f = Standings.sandbox_fixture!(Map.get(context, :tracks, :standard))
    Fixtures.set_round_state!(f.round, :draft)
    %{f: f}
  end

  @tag tracks: :both
  test "a physical closest-to-pin board awards a prize without changing scores or either leaderboard",
       %{f: f} do
    c =
      challenge!(f, %{
        sponsor_name: "Example Motors",
        prize: "Weekend drive",
        prizegiving_required: true,
        instructions: "Use the marker board",
        round_hole_ids: Enum.map(Enum.take(f.route, 2), & &1.id)
      })

    assert %{state: :draft, sponsor_name: "Example Motors", prize: "Weekend drive"} = c

    assert Repo.aggregate(from(t in TargetHole, where: t.side_competition_id == ^c.id), :count) ==
             2

    assert {:error, :invalid_transition} = open_side_competition(f.admin, c)
    open!(f, c)
    Standings.submit(f, f.group, f.entries, f.start_hole, 0)
    Standings.submit(f, f.group_b, f.entries_b, f.start_hole, 0)
    assert {:ok, %{standard: [_ | _], mystery: [_ | _]} = before} = leaderboard(f)
    scores = scores(f)
    assert scores != []
    winner = hd(f.entries).id

    assert {:error, :invalid_transition} =
             record_side_competition_result(f.admin, c, %{winner_id: winner})

    assert {:error, :invalid_transition} = close_side_competition(f.admin, c)

    assert {:ok, %{state: :closed}} =
             close_side_competition(f.admin, c, %{challenge_complete: true})

    assert {:error, :invalid_transition} = cancel_side_competition(f.admin, c)
    assert {:ok, [%{state: :closed}]} = prizegiving_blockers(f.admin, f.event.id, f.round.id)

    assert {:ok, %{state: :draft, winner_id: ^winner, distance_mm: nil} = draft} =
             record_side_competition_result(f.admin, c, %{winner_id: winner})

    assert {:error, :invalid_transition} = finalize_side_competition_result(f.admin, c)

    assert {:error, :invalid_transition} =
             record_side_competition_result(f.admin, c, %{winner_id: winner})

    assert {:ok, %{state: :verified, verified_by_id: verifier}} =
             verify_side_competition_result(f.admin, c, draft)

    assert verifier == f.admin.id

    assert {:ok, %{state: :finalized, finalized_at: %DateTime{}}} =
             finalize_side_competition_result(f.admin, c)

    assert Repo.get!(SideCompetition, c.id).state == :finalized
    assert {:ok, []} = prizegiving_blockers(f.admin, f.event.id, f.round.id)
    assert {:error, :invalid_transition} = finalize_side_competition_result(f.admin, c)
    assert {:error, :invalid_transition} = cancel_side_competition(f.admin, c)
    assert scores(f) == scores
    assert {:ok, ^before} = leaderboard(f)

    events =
      Repo.all(
        from e in AuditEvent,
          where: e.target_id == ^c.id and e.actor_staff_user_id == ^f.admin.id,
          select: e.action
      )

    assert Enum.sort(events) ==
             ~w(arm_side_competition close_side_competition create_side_competition finalize_side_competition_result open_side_competition record_side_competition_result verify_side_competition_result)
  end

  test "longest drive permits a measurement and runner-up after round finalization", %{f: f} do
    c = challenge!(f, %{type: :longest_drive})
    open!(f, c)
    Fixtures.set_round_state!(f.round, :finalized)
    assert {:ok, _} = close_side_competition(f.admin, c)
    [first, second] = f.entries

    attrs = %{
      winner_id: first.id,
      runner_up_id: second.id,
      distance_mm: 256_000,
      notes: "Marker board"
    }

    assert {:error, _} =
             record_side_competition_result(f.admin, c, %{attrs | runner_up_id: first.id})

    assert {:error, _} = record_side_competition_result(f.admin, c, %{attrs | distance_mm: -1})
    assert {:ok, result} = record_side_competition_result(f.admin, c, attrs)
    assert Map.take(result, Map.keys(attrs)) == attrs
    assert {:ok, _} = verify_side_competition_result(f.admin, c, result)
    assert {:ok, %{state: :finalized}} = finalize_side_competition_result(f.admin, c)
  end

  test "only the current active event roles may operate the board", %{f: f} do
    Standings.role!(f, "competition_manager", "active")
    c = challenge!(f)
    assert {:error, _} = Ash.update(c, %{}, action: :arm, actor: f.admin)
    assert {:ok, _} = arm_side_competition(f.admin, c)
    Fixtures.set_round_state!(f.round, :scoring_open)
    assert {:error, :forbidden} = open_side_competition(f.admin, c)
    Standings.role!(f, "event_admin", "active")
    assert {:ok, _} = open_side_competition(f.admin, c)
    assert {:error, :invalid_round_state} = challenge(f, %{})
    Standings.role!(f, "competition_manager", "active")
    assert {:ok, _} = close_side_competition(f.admin, c, %{challenge_complete: true})

    assert {:error, :forbidden} =
             record_side_competition_result(hd(f.entries), c, %{winner_id: hd(f.entries).id})

    assert {:ok, draft} =
             record_side_competition_result(f.admin, c, %{winner_id: hd(f.entries).id})

    Standings.role!(f, "competition_manager", "revoked")
    assert {:error, :forbidden} = verify_side_competition_result(f.admin, c, draft)
    assert {:error, :forbidden} = prizegiving_blockers(f.admin, f.event.id, f.round.id)
  end

  test "cancellation is terminal from draft, armed and open even with stale handles", %{f: f} do
    draft = challenge!(f)
    armed = challenge!(f)
    active = challenge!(f)
    assert {:ok, _} = arm_side_competition(f.admin, armed)
    open!(f, active)

    for c <- [draft, armed, active] do
      assert {:ok, %{state: :cancelled}} = cancel_side_competition(f.admin, c)
      assert {:error, :invalid_transition} = open_side_competition(f.admin, c)
      assert {:error, :invalid_transition} = close_side_competition(f.admin, c)
    end
  end

  test "configured category applies to winner and runner-up", %{f: f} do
    [member, other] = f.entries

    category =
      Ash.create!(CompetitionCategory, %{round_id: f.round.id, name: "Division A"},
        action: :create_internal
      )

    Ash.create!(
      RoundEntryCategoryMembership,
      %{round_id: f.round.id, round_entry_id: member.id, competition_category_id: category.id},
      action: :create_internal
    )

    c = challenge!(f, %{competition_category_id: category.id})
    open!(f, c)
    assert {:ok, _} = close_side_competition(f.admin, c, %{challenge_complete: true})

    assert {:error, :ineligible_entry} =
             record_side_competition_result(f.admin, c, %{winner_id: other.id})

    assert {:error, :ineligible_entry} =
             record_side_competition_result(f.admin, c, %{
               winner_id: member.id,
               runner_up_id: other.id
             })

    assert {:ok, _} = record_side_competition_result(f.admin, c, %{winner_id: member.id})
  end

  test "PostgreSQL rejects foreign route holes, entries, event scope and duplicate results", %{
    f: f
  } do
    other = Fixtures.setup_submit_fixture!(2)
    assert {:error, _} = challenge(f, %{type: :jackpot})
    assert {:error, _} = challenge(f, %{round_hole_ids: []})
    assert {:error, _} = challenge(f, %{round_hole_ids: [other.start_hole.id]})

    assert {:error, :forbidden} =
             create_side_competition(other.admin, f.event.id, f.round.id, %{
               type: :closest_to_pin,
               round_hole_ids: [f.start_hole.id]
             })

    c = challenge!(f)

    reject_sql(:foreign_key_violation, "UPDATE side_competitions SET event_id=$1 WHERE id=$2", [
      other.event.id,
      c.id
    ])

    reject_sql(
      :foreign_key_violation,
      "INSERT INTO side_competition_target_holes (round_id,side_competition_id,round_hole_id) VALUES ($1,$2,$3)",
      [f.round.id, c.id, other.start_hole.id]
    )

    sql =
      "INSERT INTO side_competition_results (round_id,side_competition_id,winner_id) VALUES ($1,$2,$3)"

    reject_sql(:foreign_key_violation, sql, [f.round.id, c.id, hd(other.entries).id])
    open!(f, c)
    Fixtures.set_round_state!(f.round, :scoring_closed)
    assert {:ok, _} = close_side_competition(f.admin, c)

    assert {:error, :ineligible_entry} =
             record_side_competition_result(f.admin, c, %{winner_id: hd(other.entries).id})

    assert {:ok, _} = record_side_competition_result(f.admin, c, %{winner_id: hd(f.entries).id})
    reject_sql(:unique_violation, sql, [f.round.id, c.id, List.last(f.entries).id])

    assert Repo.get_by!(SideCompetitionResult, side_competition_id: c.id).winner_id ==
             hd(f.entries).id
  end

  test "staff can replace an incorrect draft transcription only before verification", %{f: f} do
    c = challenge!(f)
    open!(f, c)
    {:ok, _} = close_side_competition(f.admin, c, %{challenge_complete: true})
    [first, second] = f.entries

    {:ok, draft} =
      record_side_competition_result(f.admin, c, %{winner_id: first.id, distance_mm: 300})

    assert {:error, :ineligible_entry} =
             correct_side_competition_result(f.admin, c, %{
               expected_updated_at: draft.updated_at,
               winner_id: Ecto.UUID.generate()
             })

    assert {:ok, corrected} =
             correct_side_competition_result(f.admin, c, %{
               expected_updated_at: draft.updated_at,
               winner_id: second.id
             })

    assert {:error, :stale_result} =
             correct_side_competition_result(f.admin, c, %{
               expected_updated_at: draft.updated_at,
               winner_id: first.id
             })

    assert {:error, :stale_result} =
             correct_side_competition_result(f.admin, c, %{winner_id: first.id})

    assert corrected.id == draft.id
    assert corrected.winner_id == second.id
    assert is_nil(corrected.distance_mm)

    assert Repo.get_by!(AuditEvent, target_id: c.id, action: "correct_side_competition_result").actor_staff_user_id ==
             f.admin.id

    assert {:error, :stale_result} = verify_side_competition_result(f.admin, c, draft)
    assert {:ok, verified} = verify_side_competition_result(f.admin, c, corrected)
    assert verified.winner_id == second.id

    assert {:error, :invalid_transition} =
             correct_side_competition_result(f.admin, c, %{
               expected_updated_at: draft.updated_at,
               winner_id: first.id
             })
  end

  test "a route edit can replace a target after pre-play cancellation", %{f: f} do
    {:ok, spare} =
      GolfScoring.GolfCatalog.configure_course_hole(
        f.event.id,
        %{course_id: f.course.id, hole_number: 19},
        actor: f.admin
      )

    {:ok, round} = GolfScoring.Competition.create_round(f.event.id, f.course.id, actor: f.admin)
    ids = Enum.map(f.catalog_holes, & &1.id)
    {:ok, [target | _]} = ConfigureRoundLayout.run(f.admin, round.id, ids)
    c = challenge!(%{f | round: round, start_hole: target})
    assert {:ok, _} = arm_side_competition(f.admin, c)
    swapped = [spare.id | tl(ids)]

    assert {:error, :side_competition_blocks_route_change} =
             ConfigureRoundLayout.run(f.admin, round.id, swapped)

    assert {:ok, %{state: :cancelled}} = cancel_side_competition(f.admin, c)
    assert {:ok, route} = ConfigureRoundLayout.run(f.admin, round.id, swapped)
    assert Enum.map(route, & &1.course_hole_id) == swapped
  end

  defp reject_sql(code, sql, ids) do
    assert {:error, %Postgrex.Error{postgres: %{code: ^code}}} =
             Repo.query(sql, Enum.map(ids, &Ecto.UUID.dump!/1), mode: :savepoint)
  end

  defp challenge(f, attrs),
    do:
      create_side_competition(
        f.admin,
        f.event.id,
        f.round.id,
        Map.merge(%{type: :closest_to_pin, round_hole_ids: [f.start_hole.id]}, attrs)
      )

  defp challenge!(f, attrs \\ %{}) do
    assert {:ok, c} = challenge(f, attrs)
    c
  end

  defp open!(f, c) do
    assert {:ok, %{state: :armed}} = arm_side_competition(f.admin, c)
    assert {:error, :invalid_transition} = open_side_competition(f.admin, c)
    Fixtures.set_round_state!(f.round, :scoring_open)
    assert {:ok, %{state: :open}} = open_side_competition(f.admin, c)
  end

  defp leaderboard(f) do
    Repo.transaction(fn ->
      round =
        Repo.one!(
          from r in GolfScoring.Competition.Round, where: r.id == ^f.round.id, lock: "FOR UPDATE"
        )

      {:ok, board, _} = LoadStandardStandings.locked_round(round)
      board
    end)
  end

  defp scores(f),
    do: Repo.all(from h in HoleResult, where: h.round_id == ^f.round.id, order_by: h.id)
end
