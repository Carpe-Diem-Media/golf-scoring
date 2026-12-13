defmodule GolfScoring.Scoring.ScorecardQueryReviewGuard do
  @moduledoc false
  use Ash.Resource.Change
  alias GolfScoring.Competition.Services.ChangeSideResult
  alias GolfScoring.Scoring.Services.OpenScoreQuery

  @impl true
  def change(changeset, [operation: :complete_query_review_internal], _context),
    do:
      Ash.Changeset.before_action(
        changeset,
        &ChangeSideResult.prepare(&1, :complete_query_review_internal)
      )

  def change(changeset, [], _context),
    do: Ash.Changeset.before_action(changeset, &OpenScoreQuery.prepare_review(&1, :card))
end
