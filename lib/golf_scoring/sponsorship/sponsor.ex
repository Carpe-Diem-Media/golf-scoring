defmodule GolfScoring.Sponsorship.Sponsor do
  @moduledoc "Reusable structured content within one event."
  use Ash.Resource,
    domain: GolfScoring.Sponsorship,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "sponsors"
    repo GolfScoring.Repo

    references do
      reference :event, on_delete: :restrict
    end

    check_constraints do
      check_constraint :state, "sponsors_state", check: "state IN ('active', 'archived')"
      check_constraint :name, "sponsors_name_present", check: "btrim(name) <> ''"
    end
  end

  actions do
    read :read do
      primary? true
      public? false
    end

    create :register do
      public? false
      accept [:event_id, :name, :description, :destination_url, :media_url]
    end

    update :edit do
      public? false
      accept [:name, :description, :destination_url, :media_url]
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
      default :active
      constraints one_of: [:active, :archived]
    end

    attribute :name, :string do
      allow_nil? false
      constraints min_length: 1, match: ~r/\A[^<>]+\z/u
    end

    attribute :description, :string do
      constraints match: ~r/\A[^<>]+\z/u
    end

    attribute :destination_url, :string
    attribute :media_url, :string
    timestamps()
  end

  relationships do
    belongs_to :event, GolfScoring.Competition.Event, allow_nil?: false
  end

  identities do
    identity :unique_id_per_event, [:id, :event_id]
  end
end
