defmodule GolfScoring.Scoring.Services.FinalizeResults do
  @moduledoc "Rechecks main competition results inside the authorized Round transition."
  import Ecto.Query, only: [from: 2]
  alias GolfScoring.Competition
  alias GolfScoring.Competition.{CompetitionSide, CompetitionSideResult, MysteryHoleRule, Round}
  alias GolfScoring.LockProtocol
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.Scorecard
  alias GolfScoring.Scoring.Services.FinalizationReadiness

  def run(actor, %Round{} = round) do
    case Competition.finalize_round(round, actor: actor) do
      {:error, %Ash.Error.Invalid{errors: [%{private_vars: [blockers: blockers]}]}} ->
        {:error, {:blocked, blockers}}

      result ->
        result
    end
  end

  @doc false
  def recheck_locked(round) do
    # All scoring writers take the Round first. Scorecards and rules serialize
    # their dependent revisions, verifications, queries and reveals.
    sides = Repo.all(from s in CompetitionSide, where: s.round_id == ^round.id, select: s.id)

    results =
      Repo.all(
        from r in CompetitionSideResult, where: r.competition_side_id in ^sides, select: r.id
      )

    cards = Repo.all(from c in Scorecard, where: c.round_id == ^round.id, select: c.id)
    rules = Repo.all(from r in MysteryHoleRule, where: r.round_id == ^round.id, select: r.id)

    case LockProtocol.acquire!(
           competition_side: sides,
           competition_side_result: results,
           score_row: cards,
           mystery_hole_rule: rules
         ) do
      {:ok, _} ->
        case FinalizationReadiness.report_locked(round) do
          {:ok, %{ready?: true}} -> {:ok, "finalized"}
          {:ok, %{blockers: blockers}} -> {:blocked, blockers}
        end

      {:error, _} ->
        {:error, "Round evidence changed while locking"}
    end
  end
end
