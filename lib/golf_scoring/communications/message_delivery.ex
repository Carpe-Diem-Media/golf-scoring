defmodule GolfScoring.Communications.MessageDelivery do
  @moduledoc "Delivery intent for one event recipient and channel."
  use Ash.Resource,
    domain: GolfScoring.Communications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "message_deliveries"
    repo GolfScoring.Repo

    references do
      reference :message_dispatch, on_delete: :restrict
    end

    identity_index_names unique_recipient_channel:
                           "message_deliveries_unique_recipient_channel_index"

    custom_indexes do
      index [:next_attempt_at, :id],
        name: "message_deliveries_due_external",
        where: "channel IN ('email','whatsapp') AND state IN ('pending','sent')"
    end

    check_constraints do
      check_constraint :attempt_count, "message_deliveries_nonnegative_attempts",
        check: "attempt_count >= 0"

      check_constraint :read_state, "message_deliveries_read_state",
        check:
          "read_state IS NULL OR (channel = 'in_app' AND state = 'delivered' AND read_state IN ('unseen', 'seen', 'acknowledged'))"

      check_constraint :state, "message_deliveries_valid_state",
        check: "state IN ('pending', 'sent', 'delivered', 'failed')"

      check_constraint :channel, "message_deliveries_valid_channel",
        check: "channel IN ('in_app','email','whatsapp')"
    end
  end

  actions do
    read :read do
      primary? true
      public? false
    end
  end

  policies do
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :attempt_count, :integer do
      allow_nil? false
      default 0
    end

    attribute :next_attempt_at, :utc_datetime_usec

    attribute :read_state, :atom do
      constraints one_of: [:unseen, :seen, :acknowledged]
    end

    attribute :recipient_identity, :string do
      allow_nil? false
      constraints min_length: 1
    end

    attribute :channel, :atom do
      allow_nil? false
      constraints one_of: [:in_app, :email, :whatsapp]
    end

    attribute :state, :atom do
      allow_nil? false
      default :pending
      constraints one_of: [:pending, :sent, :delivered, :failed]
    end

    timestamps()
  end

  relationships do
    belongs_to :message_dispatch, GolfScoring.Communications.MessageDispatch do
      allow_nil? false
    end
  end

  identities do
    identity :unique_recipient_channel, [:message_dispatch_id, :recipient_identity, :channel]
  end
end
