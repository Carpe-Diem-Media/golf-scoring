defmodule GolfScoring.Competition.EventLifecycleGuard do
  @moduledoc "Serializes and audits Event lifecycle transitions."

  use Ash.Resource.Change

  import Ecto.Query

  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.EventAuthorityLock
  alias GolfScoring.Audit
  alias GolfScoring.Competition.{Event, Round}
  alias GolfScoring.Repo

  @impl true
  def change(changeset, opts, context) do
    operation = Keyword.fetch!(opts, :operation)
    actor_id = if is_map(context.actor), do: Map.get(context.actor, :id), else: nil

    changeset
    |> Ash.Changeset.before_action(fn changeset ->
      lock_and_transition(changeset, actor_id, operation)
    end)
    |> Ash.Changeset.after_action(fn changeset, event ->
      write_audit(changeset, event, operation)
    end)
    |> cancel_event_rounds(operation, actor_id)
  end

  defp cancel_event_rounds(changeset, :cancel_event, actor_id) do
    changeset
    |> Ash.Changeset.before_transaction(fn changeset ->
      if Repo.in_transaction?() do
        Ash.Changeset.add_error(changeset, field: :state, message: "requires its own transaction")
      else
        changeset
      end
    end)
    |> Ash.Changeset.after_action(fn _, event -> cancel_rounds(event, actor_id) end)
    |> Ash.Changeset.after_transaction(fn
      _, {:ok, event} = result ->
        for id <- Repo.all(from r in Round, where: r.event_id == ^event.id, select: r.id) do
          Phoenix.PubSub.broadcast(
            GolfScoring.PubSub,
            "round:#{id}",
            {:round_standings_changed, %{round_id: id}}
          )
        end

        result

      _, error ->
        error
    end)
  end

  defp cancel_event_rounds(changeset, _, _), do: changeset

  # Round creation and lifecycle changes take this same event lock. Capture
  # prior states for the audit before changing any round.
  defp cancel_rounds(event, actor_id) do
    rounds = from r in Round, where: r.event_id == ^event.id and r.state != :cancelled

    previous =
      Repo.all(from r in rounds, order_by: r.id, lock: "FOR UPDATE", select: {r.id, r.state})

    Repo.update_all(rounds, set: [state: :cancelled, updated_at: DateTime.utc_now()])

    Enum.reduce_while(previous, {:ok, event}, fn {id, state}, result ->
      attributes = %{
        actor_staff_user_id: actor_id,
        action: "round_cancelled",
        target_type: "round",
        target_id: id,
        context: %{"event_id" => event.id, "round_id" => id},
        changes: %{"state" => %{"from" => Atom.to_string(state), "to" => "cancelled"}}
      }

      case Audit.record_staff_event(attributes, authorize?: false, return_notifications?: true) do
        {:ok, _, _} -> {:cont, result}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp lock_and_transition(changeset, actor_id, operation) do
    event_id = changeset.data.id

    with {:ok, scope} <- EventAuthorityLock.lock_scope!(event_id, [actor_id]),
         :ok <- active_event_admin(actor_id, event_id),
         {:ok, next_state} <- transition(scope.event, operation) do
      fresh_event = Repo.get!(Event, event_id)

      changeset
      |> Map.put(:data, fresh_event)
      |> Ash.Changeset.set_context(%{
        event_lifecycle_mutation: %{
          actor_id: actor_id,
          event_id: event_id,
          from_state: scope.event.state,
          to_state: next_state
        }
      })
      |> Ash.Changeset.force_change_attribute(:state, state_atom(next_state))
    else
      {:error, message} -> Ash.Changeset.add_error(changeset, field: :state, message: message)
    end
  end

  defp active_event_admin(actor_id, event_id) do
    if ActiveEventRole.authorized?(actor_id, event_id, [:event_admin]) do
      :ok
    else
      {:error, "an active EventAdmin assignment for this Event is required"}
    end
  end

  defp transition(%{state: state}, :cancel_event) when state in ["draft", "published", "live"],
    do: {:ok, "cancelled"}

  defp transition(%{state: "completed"}, :archive_event), do: {:ok, "archived"}

  defp transition(%{state: "draft", id: id}, :publish_event) do
    if Repo.exists?(from r in Round, where: r.event_id == ^id and r.state != :cancelled) do
      {:ok, "published"}
    else
      {:error, "add a non-cancelled round with a course before publishing"}
    end
  end

  defp transition(%{state: "published", id: id}, :mark_event_live) do
    if Repo.exists?(from r in Round, where: r.event_id == ^id and r.state == :ready) do
      {:ok, "live"}
    else
      {:error, "mark at least one round ready before going live"}
    end
  end

  defp transition(%{state: "live", id: id}, :complete_event) do
    states = Repo.all(from r in Round, where: r.event_id == ^id, select: r.state)

    if Event.rounds_complete?(states) do
      {:ok, "completed"}
    else
      {:error, "finalize at least one round and finalize or cancel every remaining round"}
    end
  end

  defp transition(_event, _operation) do
    {:error, "Event cannot make the requested lifecycle transition"}
  end

  defp write_audit(changeset, event, operation) do
    %{event_lifecycle_mutation: mutation} = changeset.context

    attributes = %{
      actor_staff_user_id: mutation.actor_id,
      action: audit_action(operation),
      target_type: "event",
      target_id: mutation.event_id,
      changes: %{"state" => %{"from" => mutation.from_state, "to" => mutation.to_state}}
    }

    case Audit.record_staff_event(attributes, authorize?: false, return_notifications?: true) do
      {:ok, _audit, _notifications} -> {:ok, event}
      {:ok, _audit} -> {:ok, event}
      {:error, error} -> {:error, error}
    end
  end

  defp audit_action(:publish_event), do: "event_published"
  defp audit_action(:mark_event_live), do: "event_marked_live"
  defp audit_action(:complete_event), do: "event_completed"
  defp audit_action(:archive_event), do: "event_archived"
  defp audit_action(:cancel_event), do: "event_cancelled"

  defp state_atom("published"), do: :published
  defp state_atom("live"), do: :live
  defp state_atom("completed"), do: :completed
  defp state_atom("archived"), do: :archived
  defp state_atom("cancelled"), do: :cancelled
end
