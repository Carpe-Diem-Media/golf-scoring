defmodule GolfScoring.Communications.EventMessage do
  @moduledoc "Reusable plain-text definition and its event-scoped trigger rule."
  use Ash.Resource,
    domain: GolfScoring.Communications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "event_messages"
    repo GolfScoring.Repo

    references do
      reference :event, on_delete: :restrict
      reference :round, on_delete: :restrict, match_with: [event_id: :event_id]
      reference :round_hole, on_delete: :restrict, match_with: [round_id: :round_id]
    end

    check_constraints do
      check_constraint :state, "event_messages_valid_state",
        check: "state IN ('draft', 'armed', 'scheduled', 'cancelled', 'closed')"

      check_constraint :acknowledgement, "event_messages_acknowledgement_policy",
        check:
          "acknowledgement IN ('none', 'optional', 'required') AND (acknowledgement = 'none' OR 'in_app' = ANY(channels))"

      check_constraint :body, "event_messages_plain_text",
        check: "btrim(body) <> '' AND body !~ '[<>]'"

      check_constraint :trigger, "event_messages_valid_trigger",
        check:
          "trigger IN ('manual','scheduled_time','round_started','hole_completed','next_hole_ready','holes_completed','holes_remaining','round_completed')"
    end
  end

  actions do
    read :read do
      primary? true
      public? false
    end

    create :record do
      public? false

      accept [
        :body,
        :acknowledgement,
        :trigger,
        :milestone,
        :audience,
        :audience_id,
        :channels,
        :event_id,
        :round_id,
        :round_hole_id
      ]
    end

    update :arm do
      public? false
      accept [:armed_at]
      change set_attribute(:state, :armed)
    end

    update :schedule do
      public? false
      accept [:scheduled_at]
      change set_attribute(:state, :scheduled)
    end

    update :close do
      public? false
      accept []
      change set_attribute(:state, :closed)
    end

    update :cancel do
      public? false
      accept []
      change set_attribute(:state, :cancelled)
    end
  end

  policies do
    policy always() do
      forbid_if always()
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :acknowledgement, :atom do
      allow_nil? false
      default :none
      constraints one_of: [:none, :optional, :required]
    end

    attribute :body, :string do
      allow_nil? false
      constraints min_length: 1, match: ~r/\A[^<>]+\z/u
    end

    attribute :trigger, :atom do
      allow_nil? false

      constraints one_of: [
                    :manual,
                    :scheduled_time,
                    :round_started,
                    :hole_completed,
                    :next_hole_ready,
                    :holes_completed,
                    :holes_remaining,
                    :round_completed
                  ]
    end

    attribute :milestone, :integer do
      allow_nil? true
    end

    attribute :audience, :atom do
      allow_nil? false

      constraints one_of: [
                    :all_event_players,
                    :specific_player,
                    :playing_group,
                    :side,
                    :organisers
                  ]
    end

    attribute :audience_id, :uuid do
      allow_nil? true
    end

    attribute :channels, {:array, :atom} do
      allow_nil? false
      constraints min_length: 1, nil_items?: false, items: [one_of: [:in_app, :email, :whatsapp]]
    end

    attribute :scheduled_at, :utc_datetime_usec do
      allow_nil? true
    end

    attribute :armed_at, :utc_datetime_usec do
      allow_nil? true
    end

    attribute :state, :atom do
      allow_nil? false
      default :draft
      constraints one_of: [:draft, :armed, :scheduled, :cancelled, :closed]
    end

    timestamps()
  end

  relationships do
    belongs_to :event, GolfScoring.Competition.Event do
      allow_nil? false
    end

    belongs_to :round, GolfScoring.Competition.Round do
      allow_nil? true
    end

    belongs_to :round_hole, GolfScoring.Competition.RoundHole do
      allow_nil? true
    end
  end
end
