defmodule GolfScoring.Communications.MessageDispatch do
  @moduledoc "One deterministic occurrence of an event message."
  use Ash.Resource,
    domain: GolfScoring.Communications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "message_dispatches"
    repo GolfScoring.Repo

    references do
      reference :event_message, on_delete: :restrict
    end

    identity_index_names unique_occurrence: "message_dispatches_unique_occurrence_index"

    check_constraints do
      check_constraint :state, "message_dispatches_valid_state",
        check: "state IN ('pending', 'dispatching', 'partially_completed', 'completed', 'failed')"
    end
  end

  actions do
    read :read do
      primary? true
      public? false
    end

    create :record do
      public? false
      accept [:trigger_identity, :event_message_id]
    end
  end

  policies do
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :trigger_identity, :string do
      allow_nil? false
      constraints min_length: 1
    end

    attribute :state, :atom do
      allow_nil? false
      default :pending
      constraints one_of: [:pending, :dispatching, :partially_completed, :completed, :failed]
    end

    timestamps()
  end

  relationships do
    belongs_to :event_message, GolfScoring.Communications.EventMessage do
      allow_nil? false
    end
  end

  identities do
    identity :unique_occurrence, [:event_message_id, :trigger_identity]
  end
end
