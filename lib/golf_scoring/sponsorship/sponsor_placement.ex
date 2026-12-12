defmodule GolfScoring.Sponsorship.SponsorPlacement do
  @moduledoc "One event, route hole or physical-board challenge placement."
  use Ash.Resource,
    domain: GolfScoring.Sponsorship,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sponsor_placements"
    repo GolfScoring.Repo

    references do
      reference :event, on_delete: :restrict
      reference :sponsor, on_delete: :restrict, match_with: [event_id: :event_id]
      reference :round, on_delete: :restrict, match_with: [event_id: :event_id]
      # Removing a pre-play route hole also removes its display slot.
      reference :round_hole, on_delete: :delete, match_with: [round_id: :round_id]
      reference :side_competition, on_delete: :restrict, match_with: [event_id: :event_id]
    end

    check_constraints do
      check_constraint :state, "sponsor_placements_state",
        check: "state IN ('draft', 'published', 'archived')"

      check_constraint :scope, "sponsor_placements_target",
        check: """
        (scope = 'event' AND round_id IS NULL AND round_hole_id IS NULL AND side_competition_id IS NULL) OR
        (scope = 'round_hole' AND round_id IS NOT NULL AND round_hole_id IS NOT NULL AND side_competition_id IS NULL) OR
        (scope = 'side_competition' AND round_id IS NULL AND round_hole_id IS NULL AND side_competition_id IS NOT NULL)
        """
    end
  end

  actions do
    read :read do
      primary? true
      public? false
    end

    create :place do
      public? false
      accept [:event_id, :sponsor_id, :scope, :round_id, :round_hole_id, :side_competition_id]
    end

    update :publish do
      public? false
      accept []
      change set_attribute(:state, :published)
    end

    update :archive do
      public? false
      accept []
      change set_attribute(:state, :archived)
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
      constraints one_of: [:draft, :published, :archived]
    end

    attribute :scope, :atom do
      allow_nil? false
      constraints one_of: [:event, :round_hole, :side_competition]
    end

    timestamps()
  end

  relationships do
    belongs_to :event, GolfScoring.Competition.Event, allow_nil?: false
    belongs_to :sponsor, GolfScoring.Sponsorship.Sponsor, allow_nil?: false
    belongs_to :round, GolfScoring.Competition.Round
    belongs_to :round_hole, GolfScoring.Competition.RoundHole
    belongs_to :side_competition, GolfScoring.SideCompetitions.SideCompetition
  end
end
