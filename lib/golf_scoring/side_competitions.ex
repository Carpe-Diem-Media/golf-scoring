defmodule GolfScoring.SideCompetitions do
  @moduledoc "Physical-board prizes independent of scoring and leaderboard results."
  use Ash.Domain
  alias GolfScoring.SideCompetitions.Board

  resources do
    resource GolfScoring.SideCompetitions.SideCompetition
    resource GolfScoring.SideCompetitions.TargetHole
    resource GolfScoring.SideCompetitions.SideCompetitionResult
  end

  defdelegate create_side_competition(actor, event_id, round_id, attrs), to: Board, as: :create
  def arm_side_competition(actor, challenge), do: Board.change(actor, challenge, :arm)
  def open_side_competition(actor, challenge), do: Board.change(actor, challenge, :open)

  @doc "During live scoring, staff must confirm the physical challenge has ended with %{challenge_complete: true}."
  def close_side_competition(actor, challenge, confirmation \\ %{}),
    do: Board.change(actor, challenge, :close, confirmation)

  def cancel_side_competition(actor, challenge), do: Board.change(actor, challenge, :cancel)

  def record_side_competition_result(actor, challenge, attrs),
    do: Board.change(actor, challenge, :record, attrs)

  @doc "Replaces a draft matching :expected_updated_at. Omitted optional fields are cleared."
  def correct_side_competition_result(actor, challenge, attrs),
    do: Board.change(actor, challenge, :correct, attrs)

  def verify_side_competition_result(actor, challenge, reviewed_draft),
    do: Board.change(actor, challenge, :verify, reviewed_draft)

  def finalize_side_competition_result(actor, challenge),
    do: Board.change(actor, challenge, :finalize)

  defdelegate prizegiving(actor, event_id, round_id), to: Board
  defdelegate prizegiving_blockers(actor, event_id, round_id), to: Board
end
