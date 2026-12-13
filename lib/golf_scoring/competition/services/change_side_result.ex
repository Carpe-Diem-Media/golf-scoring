defmodule GolfScoring.Competition.Services.ChangeSideResult do
  @moduledoc """
  Serializes readiness, finalization and reopening of a main competition Side.
  The supplied record identifies the expected version, never the scoring evidence.
  """

  import Ecto.Query, only: [from: 2]
  alias Ash.Changeset
  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.{EventAuthorityLock, StaffUser}
  alias GolfScoring.Audit

  alias GolfScoring.Competition.{
    CompetitionSideMembership,
    CompetitionSideResult,
    MysteryHoleRule,
    RoundCompetition
  }

  alias GolfScoring.LockProtocol
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.Scorecard
  alias GolfScoring.Scoring.ScoreQuery
  alias GolfScoring.Scoring.Services.FinalizationReadiness

  @gate {__MODULE__, :write}

  def run(actor, event, round, expected, action, reason) do
    with false <- Repo.in_transaction?(),
         %StaffUser{id: actor_id} <- actor,
         %CompetitionSideResult{id: id, competition_side_id: side} <- expected,
         true <- Enum.all?([actor_id, event, round, id, side], &(Ecto.UUID.dump(&1) != :error)),
         {:ok, reason} <- validate_reason(action, reason) do
      Repo.transaction(fn ->
        authorize!(actor_id, event, action)
        {locked_side, result} = lock!(event, round, expected)
        {target, values} = transition!(event, round, locked_side, result, action)
        updated = write!(result, action, target)
        audit!(actor_id, event, round, result, updated, values, reason)
        updated
      end)
    else
      true -> {:error, :outer_transaction_required}
      {:error, reason} -> {:error, reason}
      _ -> {:error, :invalid_scope}
    end
  end

  defp validate_reason(:reopen, reason) do
    if is_binary(reason) and String.valid?(reason) and String.trim(reason) != "",
      do: {:ok, String.trim(reason)},
      else: {:error, :reason_required}
  end

  defp validate_reason(action, nil) when action in [:mark_ready_to_finalize, :finalize],
    do: {:ok, nil}

  defp validate_reason(_, _), do: {:error, :invalid_action}

  defp authorize!(actor, event, action) do
    # There is no persisted delegation for manager reopening.
    roles = if action == :reopen, do: [:event_admin], else: [:event_admin, :competition_manager]

    with {:ok, _} <- EventAuthorityLock.lock_scope!(event, [actor]),
         true <- ActiveEventRole.authorized?(actor, event, roles) do
      :ok
    else
      _ -> Repo.rollback(:forbidden)
    end
  end

  defp lock!(event, round, expected) do
    side_id = expected.competition_side_id
    [%{row: locked_round}] = acquire!(round: [round])

    unless locked_round.event_id == event and
             locked_round.state in ["scoring_open", "scoring_closed"],
           do: Repo.rollback(:invalid_round)

    [%{row: side}, %{row: locked}] =
      acquire!(competition_side: [side_id], competition_side_result: [expected.id])

    unless locked.competition_side_id == side_id and primary_side?(side, event, round),
      do: Repo.rollback(:invalid_scope)

    result = Repo.get!(CompetitionSideResult, expected.id)

    unless result.state == expected.state and result.updated_at == expected.updated_at,
      do: Repo.rollback(:stale_result)

    {side, result}
  end

  defp primary_side?(side, event, round) do
    side.round_id == round and
      Repo.exists?(
        from c in RoundCompetition,
          where:
            c.id == ^side.round_competition_id and c.event_id == ^event and
              c.round_id == ^round and c.is_primary
      )
  end

  defp acquire!(requests) do
    case LockProtocol.acquire!(requests) do
      {:ok, %{acquired: locks}} -> locks
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp transition!(_, _, _, %{state: :finalized}, :reopen), do: {:review_required, %{}}

  defp transition!(event, round, side, result, action) do
    target =
      case {result.state, action} do
        {state, :mark_ready_to_finalize} when state in [:provisional, :review_required] ->
          :ready_to_finalize

        {:ready_to_finalize, :finalize} ->
          :finalized

        _ ->
          Repo.rollback(:invalid_transition)
      end

    cards =
      Repo.all(
        from c in Scorecard,
          join: m in CompetitionSideMembership,
          on: m.round_entry_id == c.round_entry_id,
          where: m.competition_side_id == ^side.id and c.round_id == ^round,
          select: c.id
      )

    rules = Repo.all(from r in MysteryHoleRule, where: r.round_id == ^round, select: r.id)
    acquire!(score_row: cards, mystery_hole_rule: rules)

    if result.state == :review_required and action == :mark_ready_to_finalize do
      complete_query_reviews!(cards)
    end

    case FinalizationReadiness.check_locked_side(event, round, side, result.state) do
      {:ok, values} -> {target, values}
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  # A terminal decision leaves the card under review. Only clear that hold here,
  # where a failed readiness check rolls back both the card and side transitions.
  defp complete_query_reviews!(cards) do
    Repo.all(
      from c in Scorecard,
        join: q in ScoreQuery,
        on: q.scorecard_id == c.id,
        where:
          c.id in ^cards and c.state == :review_required and
            q.status in [:resolved, :dismissed] and q.resolved_at >= c.updated_at,
        distinct: true
    )
    |> Enum.each(&write!(&1, :complete_query_review_internal, :complete))
  end

  defp write!(result, action, target) do
    token = make_ref()
    Process.put(@gate, {token, result.id, action, target})

    try do
      result
      |> Changeset.for_update(action, %{})
      |> Changeset.set_context(%{side_transition: token})
      |> Ash.update(authorize?: false)
      |> case do
        {:ok, updated} -> updated
        {:error, error} -> Repo.rollback(error)
      end
    after
      Process.delete(@gate)
    end
  end

  @doc false
  def prepare(changeset, action) do
    id = changeset.data.id
    token = changeset.context[:side_transition]

    case Process.delete(@gate) do
      {^token, ^id, ^action, target} when is_reference(token) ->
        Changeset.force_change_attribute(changeset, :state, target)

      _ ->
        Changeset.add_error(changeset,
          field: :state,
          message: "requires a locked side transition"
        )
    end
  end

  defp audit!(actor, event, round, result, updated, values, reason) do
    action =
      case updated.state do
        :finalized -> "finalize_side_result"
        :review_required -> "reopen_side_result"
        :ready_to_finalize -> "mark_side_ready_to_finalize"
      end

    attrs = %{
      actor_staff_user_id: actor,
      action: action,
      target_type: "CompetitionSideResult",
      target_id: result.id,
      reason: reason,
      context: %{
        event_id: event,
        round_id: round,
        competition_side_id: result.competition_side_id
      },
      changes: %{
        state: %{from: result.state, to: updated.state},
        subtotals: values,
        result_updated_at: DateTime.to_iso8601(updated.updated_at)
      }
    }

    case Audit.record_staff_event(attrs, authorize?: false, return_notifications?: true) do
      {:ok, _, _} -> :ok
      {:error, error} -> Repo.rollback(error)
    end
  end
end
