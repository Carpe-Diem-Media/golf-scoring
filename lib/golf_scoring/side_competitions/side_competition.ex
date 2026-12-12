defmodule GolfScoring.SideCompetitions.SideCompetition do
  @moduledoc "One physical-board challenge with an optional round category."
  use Ash.Resource,
    domain: GolfScoring.SideCompetitions,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "side_competitions"
    repo GolfScoring.Repo

    references do
      reference :event, on_delete: :restrict
      reference :round, on_delete: :restrict, match_with: [event_id: :event_id]
      reference :competition_category, on_delete: :restrict, match_with: [round_id: :round_id]
    end

    check_constraints do
      check_constraint :type, "side_competitions_type",
        check: "type IN ('closest_to_pin','longest_drive')"

      check_constraint :state, "side_competitions_state",
        check: "state IN ('draft','armed','open','closed','finalized','cancelled')"
    end
  end

  actions do
    read :read do
      primary? true
      public? false
    end

    create :configure do
      public? false

      accept [
        :event_id,
        :round_id,
        :type,
        :competition_category_id,
        :sponsor_name,
        :prize,
        :prizegiving_required,
        :instructions,
        :visibility
      ]
    end

    for {action, state} <- [
          arm: :armed,
          open: :open,
          close: :closed,
          finalize: :finalized,
          cancel: :cancelled
        ] do
      update action do
        public? false
        accept []
        change set_attribute(:state, state)
      end
    end
  end

  policies do
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :type, :atom do
      allow_nil? false
      constraints one_of: [:closest_to_pin, :longest_drive]
    end

    attribute :state, :atom do
      allow_nil? false
      default :draft
      constraints one_of: [:draft, :armed, :open, :closed, :finalized, :cancelled]
    end

    attribute :visibility, :atom do
      allow_nil? false
      default :organiser_only
      constraints one_of: [:live, :organiser_only, :reveal_after_round]
    end

    attribute :prizegiving_required, :boolean do
      allow_nil? false
      default false
    end

    for field <- [:sponsor_name, :prize, :instructions] do
      attribute field, :string do
        constraints match: ~r/\A[^<>]+\z/u
      end
    end

    timestamps()
  end

  relationships do
    belongs_to :event, GolfScoring.Competition.Event, allow_nil?: false
    belongs_to :round, GolfScoring.Competition.Round, allow_nil?: false
    belongs_to :competition_category, GolfScoring.Competition.CompetitionCategory
    has_many :target_holes, GolfScoring.SideCompetitions.TargetHole
    has_one :result, GolfScoring.SideCompetitions.SideCompetitionResult
  end

  identities do
    identity :unique_id_per_round, [:id, :round_id]
    identity :unique_id_per_event, [:id, :event_id]
  end
end
