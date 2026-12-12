defmodule GolfScoring.Communications.Audience do
  @moduledoc false
  import Ecto.Query
  alias GolfScoring.Accounts.{EventStaffAssignment, StaffUser}
  alias GolfScoring.Competition.{CompetitionSideMembership, RoundEntry}
  alias GolfScoring.Repo

  def valid?(%{audience: :playing_group, audience_id: nil, round_id: round}),
    do: not is_nil(round)

  def valid?(%{audience: type, audience_id: nil}) when type in [:all_event_players, :organisers],
    do: true

  def valid?(%{audience: type, audience_id: id} = message)
      when type in [:specific_player, :playing_group, :side] and not is_nil(id),
      do: resolve(message, nil) != []

  def valid?(_), do: false

  def resolve(%{audience: :organisers, event_id: event_id}, _group) do
    from(a in EventStaffAssignment,
      join: s in StaffUser,
      on: s.id == a.staff_user_id,
      where: a.event_id == ^event_id and a.status == :active and s.status == :active,
      where: a.role in [:event_admin, :competition_manager],
      distinct: true,
      select: s.id
    )
    |> Repo.all()
    |> Enum.map(&"staff:#{&1}")
  end

  def resolve(message, group) do
    entries =
      from e in RoundEntry,
        where:
          e.event_id == ^message.event_id and e.registration_status in [:expected, :checked_in]

    entries =
      if message.round_id && message.audience != :all_event_players,
        do: where(entries, [e], e.round_id == ^message.round_id),
        else: entries

    entries = if group, do: where(entries, [e], e.playing_group_id == ^group), else: entries

    entries
    |> target(message)
    |> select([e], e.player_id)
    |> distinct(true)
    |> Repo.all()
    |> Enum.map(&"player:#{&1}")
  end

  defp target(query, %{audience: :specific_player, audience_id: id}),
    do: where(query, [e], e.player_id == ^id)

  defp target(query, %{audience: :playing_group, audience_id: id}) when not is_nil(id),
    do: where(query, [e], e.playing_group_id == ^id)

  defp target(query, %{audience: :side, audience_id: id}) do
    from e in query,
      join: m in CompetitionSideMembership,
      on: m.round_entry_id == e.id,
      where: m.competition_side_id == ^id
  end

  defp target(query, %{audience: type}) when type in [:all_event_players, :playing_group],
    do: query
end
