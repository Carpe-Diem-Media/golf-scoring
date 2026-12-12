defmodule GolfScoring.SideCompetitions.Board do
  @moduledoc false
  import Ecto.Query, only: [from: 2]
  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.{EventAuthorityLock, StaffUser}
  alias GolfScoring.{Audit, Repo}
  alias GolfScoring.Scoring.Services.FinalizationReadiness

  alias GolfScoring.Competition.{
    CompetitionCategory,
    Player,
    PlayingGroup,
    Round,
    RoundEntry,
    RoundEntryCategoryMembership,
    RoundHole,
    StartingPositionLabel
  }

  alias GolfScoring.SideCompetitions.{SideCompetition, SideCompetitionResult, TargetHole}

  @managers [:event_admin, :competition_manager]
  @internal [authorize?: false, return_notifications?: true]

  def create(actor, event_id, round_id, %{round_hole_ids: [_ | _] = ids} = attrs)
      when is_list(ids) do
    transaction(actor, event_id, round_id, @managers, fn round ->
      validate_keys!(attrs)
      unless round.state in [:draft, :ready], do: Repo.rollback(:invalid_round_state)
      holes = Enum.map(ids, &uuid!/1)

      count =
        Repo.aggregate(
          from(h in RoundHole, where: h.round_id == ^round.id and h.id in ^holes),
          :count
        )

      if count != length(holes), do: Repo.rollback(:invalid_targets)

      params =
        Map.drop(attrs, [:round_hole_ids])
        |> Map.merge(%{event_id: round.event_id, round_id: round.id})

      challenge = insert(SideCompetition, :configure, params)

      for hole <- holes do
        insert(TargetHole, :attach, %{
          side_competition_id: challenge.id,
          round_id: round.id,
          round_hole_id: hole
        })
      end

      audit(actor, challenge, "create_side_competition", %{round_hole_ids: holes})
      challenge
    end)
  end

  def create(_, _, _, _), do: {:error, :invalid_targets}

  def prizegiving_blockers(actor, event_id, round_id) do
    transaction(actor, event_id, round_id, @managers, fn round ->
      round.id |> challenges() |> Enum.filter(&pending_prize?/1)
    end)
  end

  defp pending_prize?(c), do: c.prizegiving_required and c.state != :finalized

  defp challenges(round_id) do
    Repo.all(from c in SideCompetition, where: c.round_id == ^round_id, order_by: c.id)
  end

  @doc "Read the main results and physical boards under the same event and round locks."
  def prizegiving(actor, event_id, round_id) do
    transaction(actor, event_id, round_id, @managers, fn round ->
      boards = challenges(round.id)
      pending = Enum.filter(boards, &pending_prize?/1)
      official = official_results?(round)

      holes =
        Repo.all(
          from h in RoundHole,
            where: h.round_id == ^round.id,
            order_by: h.display_hole_number,
            select: {h.display_hole_number, h.id}
        )

      targets =
        Repo.all(from t in TargetHole, where: t.round_id == ^round.id)
        |> Enum.group_by(& &1.side_competition_id, & &1.round_hole_id)

      results =
        Repo.all(from r in SideCompetitionResult, where: r.round_id == ^round.id)
        |> Map.new(&{&1.side_competition_id, &1})

      categories =
        Repo.all(
          from c in CompetitionCategory,
            where: c.round_id == ^round.id,
            order_by: c.name,
            select: {c.name, c.id}
        )

      %{
        ready?: official and pending == [],
        official?: official,
        pending: pending,
        state: round.state,
        admin?: ActiveEventRole.authorized?(actor.id, event_id, [:event_admin]),
        boards: boards,
        holes: holes,
        categories: categories,
        players: player_options(round.id),
        targets: targets,
        results: results
      }
    end)
  end

  defp player_options(round_id) do
    entries =
      Repo.all(
        from e in RoundEntry,
          join: p in Player,
          on: p.id == e.player_id,
          left_join: g in PlayingGroup,
          on: g.id == e.playing_group_id,
          left_join: h in RoundHole,
          on: h.id == g.starting_round_hole_id,
          where: e.round_id == ^round_id,
          order_by: [p.surname, p.first_name, e.id],
          select:
            {fragment("? || ' ' || ?", p.first_name, p.surname), e.id, h.display_hole_number,
             g.starting_position}
      )

    counts = Enum.frequencies_by(entries, &elem(&1, 0))

    Enum.map(entries, fn {name, id, hole, position} ->
      if counts[name] > 1 do
        {"#{name} (#{start_label(hole, position)}, #{String.slice(id, -8, 8)})", id}
      else
        {name, id}
      end
    end)
  end

  defp start_label(nil, _), do: "Unassigned"
  defp start_label(_, nil), do: "Unassigned"
  defp start_label(hole, position), do: StartingPositionLabel.format(hole, position)

  @doc "Required physical prizes and the official-results gate in a manager snapshot."
  def prizegiving_counts(round, report) do
    %{
      pending: Enum.count(challenges(round.id), &pending_prize?/1),
      official?: round.state == :finalized and official_evidence?(report)
    }
  end

  defp official_results?(%Round{state: :finalized} = round) do
    # A finalized round cannot be finalized again. All other checks still apply.
    {:ok, report} = FinalizationReadiness.report_locked(round)
    official_evidence?(report)
  end

  defp official_results?(_), do: false

  defp official_evidence?(report),
    do: Enum.reject(report.blockers, &(&1 == :scoring_not_closed)) == []

  def change(actor, challenge, action, attrs \\ %{})

  def change(actor, %SideCompetition{} = challenge, action, attrs) when is_map(attrs) do
    roles = if action == :open, do: [:event_admin], else: @managers

    transaction(actor, challenge.event_id, challenge.round_id, roles, fn round ->
      id = uuid!(challenge.id)

      current =
        Repo.one(
          from c in SideCompetition,
            where: c.id == ^id and c.round_id == ^round.id,
            lock: "FOR UPDATE"
        ) || Repo.rollback(:not_found)

      updated = transition(action, current, round, actor, attrs)
      audit(actor, current, action_name(action), %{round_state: round.state})
      updated
    end)
  end

  def change(_, _, _, _), do: {:error, :invalid_input}

  defp transaction(%StaffUser{id: id}, event_id, round_id, roles, fun) do
    Repo.transaction(fn ->
      event_id = uuid!(event_id)
      round_id = uuid!(round_id)
      staff_id = uuid!(id)

      with {:ok, scope} <- EventAuthorityLock.lock_scope!(event_id, [staff_id]),
           true <- ActiveEventRole.authorized?(staff_id, event_id, roles),
           false <- scope.event.state in ["cancelled", "archived"],
           %Round{state: state} = round when state != :cancelled <-
             Repo.one(
               from r in Round,
                 where: r.id == ^round_id and r.event_id == ^event_id,
                 lock: "FOR UPDATE"
             ) do
        fun.(round)
      else
        _ -> Repo.rollback(:forbidden)
      end
    end)
  end

  defp transaction(_, _, _, _, _), do: {:error, :forbidden}

  defp transition(:arm, %{state: :draft} = c, %{state: state}, _, _)
       when state in [:draft, :ready], do: update(c, :arm)

  defp transition(:open, %{state: :armed} = c, %{state: :scoring_open}, _, _),
    do: update(c, :open)

  defp transition(:close, %{state: :open} = c, %{state: state}, _, _)
       when state in [:scoring_closed, :finalized], do: update(c, :close)

  defp transition(:close, %{state: :open} = c, %{state: :scoring_open}, _, %{
         challenge_complete: true
       }),
       do: update(c, :close)

  defp transition(:cancel, %{state: state} = c, %{state: round_state}, _, _)
       when state in [:draft, :armed, :open] do
    # Pre-play targets must not pin the draft route. The creation audit retains their IDs.
    if round_state in [:draft, :ready] do
      Repo.delete_all(from t in TargetHole, where: t.side_competition_id == ^c.id)
    end

    update(c, :cancel)
  end

  defp transition(action, %{state: :closed} = c, _, actor, attrs)
       when action in [:record, :correct, :verify, :finalize] do
    result = Repo.get_by(SideCompetitionResult, side_competition_id: c.id)
    result_change(action, c, result, actor, attrs)
  end

  defp transition(_, _, _, _, _), do: Repo.rollback(:invalid_transition)

  defp result_change(:record, c, nil, _, attrs) do
    validate_keys!(attrs)
    params = Map.merge(attrs, %{round_id: c.round_id, side_competition_id: c.id})
    eligible!(c, params)
    insert(SideCompetitionResult, :record, params)
  end

  defp result_change(:correct, c, %{state: :draft} = result, _, attrs) do
    validate_keys!(attrs)
    {expected, attrs} = Map.pop(attrs, :expected_updated_at)
    if expected != result.updated_at, do: Repo.rollback(:stale_result)
    eligible!(c, attrs)
    params = Map.merge(%{runner_up_id: nil, distance_mm: nil, notes: nil}, attrs)
    update(result, :correct, params)
  end

  defp result_change(:verify, c, %{state: :draft} = result, actor, reviewed) do
    fields = [:id, :winner_id, :runner_up_id, :distance_mm, :notes]
    if Map.take(reviewed, fields) != Map.take(result, fields), do: Repo.rollback(:stale_result)

    eligible!(c, result)
    update(result, :verify, %{verified_by_id: actor.id})
  end

  defp result_change(:finalize, c, %{state: :verified} = result, _, _) do
    eligible!(c, result)
    final = update(result, :finalize, %{finalized_at: DateTime.utc_now()})
    update(c, :finalize)
    final
  end

  defp result_change(_, _, _, _, _), do: Repo.rollback(:invalid_transition)

  defp eligible!(challenge, attrs) do
    ids =
      [Map.get(attrs, :winner_id) | List.wrap(Map.get(attrs, :runner_up_id))]
      |> Enum.map(&uuid!/1)

    entries =
      from e in RoundEntry,
        where:
          e.round_id == ^challenge.round_id and e.id in ^ids and
            e.registration_status in [:expected, :checked_in]

    eligible =
      case challenge.competition_category_id do
        nil ->
          entries

        category ->
          from e in entries,
            join: m in RoundEntryCategoryMembership,
            on: m.round_entry_id == e.id and m.competition_category_id == ^category
      end

    if Repo.aggregate(eligible, :count) != length(ids), do: Repo.rollback(:ineligible_entry)
  end

  defp action_name(action) when action in [:record, :correct, :verify, :finalize],
    do: "#{action}_side_competition_result"

  defp action_name(action), do: "#{action}_side_competition"

  defp audit(actor, c, action, context) do
    Audit.record_staff_event(
      %{
        actor_staff_user_id: actor.id,
        action: action,
        target_type: "SideCompetition",
        target_id: c.id,
        context: Map.merge(context, %{event_id: c.event_id, round_id: c.round_id})
      },
      @internal
    )
    |> unwrap()
  end

  defp insert(resource, action, attrs),
    do: Ash.create(resource, attrs, [action: action] ++ @internal) |> unwrap()

  defp update(resource, action, attrs \\ %{}),
    do: Ash.update(resource, attrs, [action: action] ++ @internal) |> unwrap()

  defp unwrap({:ok, row, _}), do: row
  defp unwrap({:error, error}), do: Repo.rollback(error)

  defp validate_keys!(attrs) do
    unless Enum.all?(Map.keys(attrs), &is_atom/1), do: Repo.rollback(:invalid_input)
  end

  defp uuid!(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      :error -> Repo.rollback(:invalid_id)
    end
  end
end
