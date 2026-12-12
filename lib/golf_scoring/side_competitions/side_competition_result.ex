defmodule GolfScoring.SideCompetitions.SideCompetitionResult do
  @moduledoc "Staff transcription of a physical board. The winner need not have a recorded distance."
  use Ash.Resource,
    domain: GolfScoring.SideCompetitions,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "side_competition_results"
    repo GolfScoring.Repo

    references do
      reference :side_competition, on_delete: :restrict, match_with: [round_id: :round_id]
      reference :winner, on_delete: :restrict, match_with: [round_id: :round_id]
      reference :runner_up, on_delete: :restrict, match_with: [round_id: :round_id]
      reference :verified_by, on_delete: :restrict
      reference :round, on_delete: :restrict
    end

    check_constraints do
      check_constraint :distance_mm, "side_competition_results_distance",
        check: "distance_mm >= 0"

      check_constraint :runner_up_id, "side_competition_results_distinct",
        check: "runner_up_id <> winner_id"

      check_constraint :state, "side_competition_results_lifecycle",
        check: """
        (state = 'draft' AND verified_by_id IS NULL AND finalized_at IS NULL) OR
        (state = 'verified' AND verified_by_id IS NOT NULL AND finalized_at IS NULL) OR
        (state = 'finalized' AND verified_by_id IS NOT NULL AND finalized_at IS NOT NULL)
        """
    end
  end

  actions do
    read :read do
      primary? true
      public? false
    end

    create :record do
      public? false
      accept [:round_id, :side_competition_id, :winner_id, :runner_up_id, :distance_mm, :notes]
    end

    update :correct do
      public? false
      accept [:winner_id, :runner_up_id, :distance_mm, :notes]
    end

    update :verify do
      public? false
      accept [:verified_by_id]
      change set_attribute(:state, :verified)
    end

    update :finalize do
      public? false
      accept [:finalized_at]
      change set_attribute(:state, :finalized)
    end
  end

  policies do
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :state, :atom do
      allow_nil? false
      default :draft
      constraints one_of: [:draft, :verified, :finalized]
    end

    attribute :distance_mm, :integer do
      constraints min: 0
    end

    attribute :notes, :string
    attribute :finalized_at, :utc_datetime_usec
    timestamps()
  end

  relationships do
    belongs_to :round, GolfScoring.Competition.Round, allow_nil?: false
    belongs_to :side_competition, GolfScoring.SideCompetitions.SideCompetition, allow_nil?: false
    belongs_to :winner, GolfScoring.Competition.RoundEntry, allow_nil?: false
    belongs_to :runner_up, GolfScoring.Competition.RoundEntry
    belongs_to :verified_by, GolfScoring.Accounts.StaffUser
  end

  identities do
    identity :one_result, [:side_competition_id]
  end
end
