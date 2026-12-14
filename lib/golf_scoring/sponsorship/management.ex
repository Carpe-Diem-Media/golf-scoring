defmodule GolfScoring.Sponsorship.Management do
  @moduledoc false
  import Ecto.Query, only: [from: 2]
  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Accounts.{EventAuthorityLock, StaffUser}
  alias GolfScoring.Competition.{Round, RoundHole}
  alias GolfScoring.Repo
  alias GolfScoring.SideCompetitions.{SideCompetition, TargetHole}
  alias GolfScoring.Sponsorship.{Content, Sponsor, SponsorPlacement}

  @internal [authorize?: false, return_notifications?: true]

  def management_view(actor, event_id) do
    manage(actor, event_id, fn event ->
      sponsors =
        Repo.all(from s in Sponsor, where: s.event_id == ^event, order_by: [s.name, s.id])

      placements =
        Repo.all(
          from p in SponsorPlacement, where: p.event_id == ^event, order_by: [p.inserted_at, p.id]
        )

      holes =
        Repo.all(
          from h in RoundHole,
            join: r in Round,
            on: r.id == h.round_id,
            where: r.event_id == ^event,
            order_by: [r.inserted_at, r.id, h.play_order],
            select: %{
              id: h.id,
              round_id: r.id,
              number: h.display_hole_number,
              order: h.play_order
            }
        )

      competitions =
        Repo.all(
          from c in SideCompetition,
            left_join: t in TargetHole,
            on: t.side_competition_id == c.id,
            left_join: h in RoundHole,
            on: h.id == t.round_hole_id,
            where: c.event_id == ^event,
            group_by: c.id,
            order_by: [c.type, c.id],
            select: %{
              id: c.id,
              type: c.type,
              round_id: c.round_id,
              prize: c.prize,
              holes:
                fragment(
                  "string_agg(?::text, ', ' ORDER BY ?)",
                  h.display_hole_number,
                  h.play_order
                )
            }
        )

      %{
        round_numbers:
          Repo.all(
            from r in Round,
              where: r.event_id == ^event,
              order_by: [r.inserted_at, r.id],
              select: r.id
          )
          |> Enum.with_index(1)
          |> Map.new(),
        sponsors: sponsors,
        placements: Enum.group_by(placements, & &1.sponsor_id),
        holes: holes,
        competitions: competitions
      }
    end)
  end

  def create_sponsor(actor, event_id, attrs) do
    manage(actor, event_id, fn event ->
      params = content!(attrs) |> Map.put(:event_id, event)
      insert(Sponsor, :register, params)
    end)
  end

  def update_sponsor(actor, event_id, id, attrs) do
    manage(actor, event_id, fn event ->
      sponsor = active_sponsor!(event, id)
      change(sponsor, :edit, content!(attrs))
    end)
  end

  def archive_sponsor(actor, event_id, id) do
    manage(actor, event_id, fn event ->
      change(active_sponsor!(event, id), :archive, %{})
    end)
  end

  def create_sponsor_placement(actor, event_id, sponsor_id, target) do
    manage(actor, event_id, fn event ->
      sponsor = active_sponsor!(event, sponsor_id)
      params = Map.merge(target!(event, target), %{event_id: event, sponsor_id: sponsor.id})
      insert(SponsorPlacement, :place, params)
    end)
  end

  def publish_sponsor_placement(actor, event_id, id) do
    manage(actor, event_id, fn event ->
      placement = placement!(event, id)
      if placement.state != :draft, do: Repo.rollback(:invalid_transition)
      sponsor = active_sponsor!(event, placement.sponsor_id)
      validate_urls!(sponsor)
      change(placement, :publish, %{})
    end)
  end

  def archive_sponsor_placement(actor, event_id, id) do
    manage(actor, event_id, fn event ->
      placement = placement!(event, id)
      if placement.state == :archived, do: Repo.rollback(:invalid_transition)
      change(placement, :archive, %{})
    end)
  end

  def published_content(actor, event_id, target) do
    manage(actor, event_id, fn event ->
      filters = Map.to_list(target!(event, target))

      Repo.all(
        from p in SponsorPlacement,
          where: ^filters,
          join: s in Sponsor,
          on: s.id == p.sponsor_id,
          where: p.event_id == ^event and p.state == :published and s.state == :active,
          order_by: [p.inserted_at, p.id],
          select: s
      )
      |> Enum.map(&Content.display/1)
    end)
  end

  # Sponsor writes, placement publication and route edits share the event lock.
  defp manage(%StaffUser{id: staff_id}, event_id, fun) do
    Repo.transaction(fn ->
      event = uuid!(event_id)
      staff = uuid!(staff_id)

      with {:ok, scope} <- EventAuthorityLock.lock_scope!(event, [staff]),
           true <- ActiveEventRole.authorized?(staff, event, [:event_admin]),
           false <- scope.event.state in ["cancelled", "archived"] do
        fun.(event)
      else
        _ -> Repo.rollback(:forbidden)
      end
    end)
  end

  defp manage(_, _, _), do: {:error, :forbidden}

  defp active_sponsor!(event, id) do
    case Repo.get_by(Sponsor, id: uuid!(id), event_id: event) do
      %{state: :active} = sponsor -> sponsor
      _ -> Repo.rollback(:inactive_or_missing_sponsor)
    end
  end

  defp placement!(event, id) do
    Repo.get_by(SponsorPlacement, id: uuid!(id), event_id: event) ||
      Repo.rollback(:placement_not_found)
  end

  defp target!(_event, :event), do: %{scope: :event}

  defp target!(event, {:round_hole, id}) do
    hole = uuid!(id)

    round =
      Repo.one(
        from h in RoundHole,
          join: r in Round,
          on: h.round_id == r.id,
          where: h.id == ^hole and r.event_id == ^event,
          select: r.id
      )

    if is_nil(round), do: Repo.rollback(:invalid_target)
    %{scope: :round_hole, round_id: round, round_hole_id: hole}
  end

  defp target!(event, {:side_competition, id}) do
    challenge = uuid!(id)

    unless Repo.exists?(
             from c in SideCompetition, where: c.id == ^challenge and c.event_id == ^event
           ),
           do: Repo.rollback(:invalid_target)

    %{scope: :side_competition, side_competition_id: challenge}
  end

  defp target!(_, _), do: Repo.rollback(:invalid_target)

  defp content!(attrs) when is_map(attrs) do
    unless Enum.all?(
             Map.keys(attrs),
             &(&1 in [:name, :description, :destination_url, :media_url])
           ),
           do: Repo.rollback(:invalid_content)

    validate_urls!(attrs)
    attrs
  end

  defp content!(_), do: Repo.rollback(:invalid_content)

  defp validate_urls!(attrs) do
    if key = Content.invalid_url_field(attrs), do: Repo.rollback({:invalid_url, key})
  end

  defp uuid!(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      :error -> Repo.rollback(:invalid_id)
    end
  end

  defp insert(resource, action, attrs),
    do: Ash.create(resource, attrs, [action: action] ++ @internal) |> unwrap()

  defp change(record, action, attrs),
    do: Ash.update(record, attrs, [action: action] ++ @internal) |> unwrap()

  defp unwrap({:ok, row, _}), do: row
  defp unwrap({:error, error}), do: Repo.rollback(error)
end
