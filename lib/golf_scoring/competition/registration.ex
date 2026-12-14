defmodule GolfScoring.Competition.Registration do
  @moduledoc "Round registration reads and entry creation, bounded by current event authority."
  import Ecto.Query

  alias GolfScoring.Accounts.{
    EventStaffAssignment,
    PlayerAccessGrant,
    PlayerAccessGrantGuard,
    StaffUser
  }

  alias GolfScoring.Competition

  alias GolfScoring.Competition.{
    EntryNames,
    Player,
    PlayingGroup,
    Round,
    RoundEntry,
    RoundHole,
    RoundTeeProfileSnapshot,
    StartingPositionLabel
  }

  alias GolfScoring.Repo
  alias GolfScoring.Scoring.HandicapSnapshot

  @managers [:event_admin, :competition_manager]
  @desk [:registration_staff | @managers]

  def load(%StaffUser{id: staff}, event, round) do
    with {:ok, event} <- Ecto.UUID.cast(event),
         {:ok, round} <- Ecto.UUID.cast(round),
         [{_, state} | _] = roles <- roles(staff, event, round) do
      manager = Enum.any?(roles, fn {role, _} -> role in @managers end)
      desk = Enum.any?(roles, fn {role, _} -> role in @desk end)
      add = manager and state in [:draft, :ready]

      %{
        portal_available?: PlayerAccessGrantGuard.portal_available?(Repo, event),
        rows: roster(event, round),
        manager: manager,
        desk: desk,
        add: add,
        players: if(add, do: event_players(event), else: [])
      }
    else
      _ -> nil
    end
  end

  defp roles(staff, event, round) do
    Repo.all(
      from a in EventStaffAssignment,
        join: u in StaffUser,
        on: a.staff_user_id == u.id and u.status == :active,
        join: r in Round,
        on: r.event_id == a.event_id and r.id == ^round,
        where:
          a.event_id == ^event and a.staff_user_id == ^staff and a.status == :active and
            a.role in [:event_admin, :competition_manager, :registration_staff, :scoring_support],
        select: {a.role, r.state}
    )
  end

  defp roster(event, round) do
    Repo.all(
      from e in RoundEntry,
        join: p in Player,
        on: p.id == e.player_id,
        left_join: g in PlayingGroup,
        on: g.id == e.playing_group_id,
        left_join: h in RoundHole,
        on: h.id == g.starting_round_hole_id,
        left_join: t in RoundTeeProfileSnapshot,
        on: t.id == e.round_tee_profile_snapshot_id,
        left_join: s in HandicapSnapshot,
        on: s.round_entry_id == e.id,
        left_join: a in PlayerAccessGrant,
        on:
          a.event_id == e.event_id and a.player_id == p.id and a.state == :active and
            (is_nil(a.expires_at) or a.expires_at > ^DateTime.utc_now()),
        where: e.round_id == ^round and e.event_id == ^event,
        order_by: [p.surname, p.first_name],
        select: %{
          id: e.id,
          entry: e,
          name: fragment("? || ' ' || ?", p.first_name, p.surname),
          tee: t.tee_set_name,
          rating: t.rating_label,
          hole: h.display_hole_number,
          position: g.starting_position,
          confirmed: s.confirmed_at,
          grant: a.id
        }
    )
    |> EntryNames.distinguish()
    |> Enum.map(fn row ->
      start =
        if row.hole && row.position, do: StartingPositionLabel.format(row.hole, row.position)

      Map.put(row, :start, start)
    end)
  end

  defp event_players(event) do
    Repo.all(
      from p in Player,
        join: e in RoundEntry,
        on: e.player_id == p.id,
        where: e.event_id == ^event,
        distinct: true,
        order_by: [p.surname, p.first_name],
        select: {p.first_name, p.surname, p.id}
    )
    |> Enum.map(fn {first, last, id} -> %{name: "#{first} #{last}", id: id} end)
    |> EntryNames.distinguish()
    |> Enum.map(&{&1.name, &1.id})
  end

  def add(actor, event, round, params) do
    case load(actor, event, round) do
      %{add: true, players: players} ->
        Repo.transaction(fn -> enter_player(actor, event, round, params, players) end)

      _ ->
        {:error, :forbidden}
    end
  end

  defp enter_player(actor, event, round, params, players) do
    with {:ok, id} <- player(params, players),
         {:ok, entry} <- Competition.add_round_entry(event, round, id, actor: actor) do
      entry
    else
      _ -> Repo.rollback(:invalid_entry)
    end
  end

  def grant_version(nil), do: ""
  def grant_version(id), do: :crypto.hash(:sha256, id) |> Base.url_encode64(padding: false)

  defp player(%{"player_id" => id}, players) when is_binary(id) and id != "" do
    if List.keymember?(players, id, 1), do: {:ok, id}, else: {:error, :unknown}
  end

  defp player(%{"first_name" => first, "surname" => last}, _)
       when is_binary(first) and is_binary(last) do
    with {:ok, p} <-
           Ash.create(Player, %{first_name: first, surname: last},
             action: :create_internal,
             authorize?: false
           ),
         do: {:ok, p.id}
  end

  defp player(_, _), do: {:error, :invalid}
end
