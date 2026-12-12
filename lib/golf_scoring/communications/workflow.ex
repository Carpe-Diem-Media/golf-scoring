defmodule GolfScoring.Communications.Workflow do
  @moduledoc "Derives replayable occurrences from committed opening audits and whole-hole receipts."
  import Ecto.Query
  alias GolfScoring.Audit.AuditEvent
  alias GolfScoring.Competition.{PlayingGroup, RoundHole}
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.HoleSubmission

  def source({:hole_submission, id}) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %HoleSubmission{} = receipt <- Repo.get(HoleSubmission, id) do
      {:ok, receipt.round_id, receipt.accepted_at, receipt}
    else
      _ -> {:error, :invalid_receipt}
    end
  end

  def source({:round_started, id}) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %AuditEvent{} = audit <-
           Repo.get_by(AuditEvent,
             target_type: "round",
             target_id: id,
             action: "round_scoring_opened"
           ) do
      {:ok, id, audit.occurred_at, :opening}
    else
      _ -> {:error, :invalid_opening}
    end
  end

  def source(_), do: {:error, :invalid_trigger}

  def occurrences(:opening, round_id) do
    groups =
      Repo.all(
        from g in PlayingGroup,
          where: g.round_id == ^round_id,
          select: {g.id, g.starting_round_hole_id}
      )

    for {group, hole} <- groups,
        occurrence <- [{:round_started, group, round_id}, {:next_hole_ready, group, hole}],
        do: occurrence
  end

  def occurrences(%HoleSubmission{} = receipt, round_id) do
    route =
      Repo.all(
        from h in RoundHole, where: h.round_id == ^round_id, order_by: h.play_order, select: h.id
      )

    index = Enum.find_index(route, &(&1 == receipt.round_hole_id))
    completed = receipt.expected_group_score_revision + 1
    group = receipt.playing_group_id

    next =
      if completed == length(route),
        do: {:round_completed, group, round_id},
        else: {:next_hole_ready, group, Enum.at(route, rem(index + 1, length(route)))}

    [
      {:hole_completed, group, receipt.round_hole_id},
      {:holes_completed, group, completed},
      {:holes_remaining, group, length(route) - completed},
      next
    ]
  end

  def matches?(message, {trigger, _, value}) do
    message.trigger == trigger and
      (message.round_hole_id || message.milestone || message.round_id) == value
  end
end
