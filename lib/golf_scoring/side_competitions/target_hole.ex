defmodule GolfScoring.SideCompetitions.TargetHole do
  @moduledoc "A target on the same round route as its challenge."
  use Ash.Resource,
    domain: GolfScoring.SideCompetitions,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "side_competition_target_holes"
    repo GolfScoring.Repo

    references do
      reference :side_competition, on_delete: :restrict, match_with: [round_id: :round_id]
      reference :round_hole, on_delete: :restrict, match_with: [round_id: :round_id]
      reference :round, on_delete: :restrict
    end
  end

  actions do
    read :read do
      primary? true
      public? false
    end

    create :attach do
      public? false
      accept [:round_id, :side_competition_id, :round_hole_id]
    end
  end

  policies do
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    uuid_primary_key :id
  end

  relationships do
    belongs_to :side_competition, GolfScoring.SideCompetitions.SideCompetition, allow_nil?: false
    belongs_to :round_hole, GolfScoring.Competition.RoundHole, allow_nil?: false
    belongs_to :round, GolfScoring.Competition.Round, allow_nil?: false
  end

  identities do
    identity :unique_target, [:side_competition_id, :round_hole_id]
  end
end
