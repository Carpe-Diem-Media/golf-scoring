defmodule GolfScoring.Scoring.PlayerRounds do
  @moduledoc "Player-facing round facts from the grant holder's entries and tee snapshots."
  import Ecto.Query
  alias GolfScoring.Accounts.PlayerAccessGrant

  alias GolfScoring.Competition.{
    Event,
    GroupRoleAssignment,
    Player,
    PlayingGroup,
    Round,
    RoundCompetition,
    RoundEntry,
    RoundHole,
    RoundTeeProfileSnapshot,
    StartingPositionLabel
  }

  alias GolfScoring.GolfCatalog.Course
  alias GolfScoring.Repo
  alias GolfScoring.Scoring.{CompetitionHandicap, HandicapSnapshot}

  def list(%PlayerAccessGrant{id: id}) do
    Repo.all(
      from a in PlayerAccessGrant,
        join: e in RoundEntry,
        on: a.event_id == e.event_id and a.player_id == e.player_id,
        join: event in Event,
        on: event.id == e.event_id,
        join: p in Player,
        on: p.id == e.player_id,
        join: r in Round,
        on: r.id == e.round_id,
        on: r.event_id == a.event_id,
        join: c in Course,
        on: c.id == r.course_id,
        left_join: g in PlayingGroup,
        on: g.id == e.playing_group_id,
        on: g.round_id == r.id,
        left_join: role in GroupRoleAssignment,
        on: role.round_id == r.id,
        on: role.playing_group_id == g.id,
        on: role.round_entry_id == e.id,
        on: role.state == :active,
        on: role.role in [:primary_scorer, :designated_verifier],
        on: r.state in [:scoring_open, :scoring_closed],
        on: e.participation_status in [:not_started, :active, :completed],
        left_join: h in RoundHole,
        on: h.id == g.starting_round_hole_id,
        left_join: t in RoundTeeProfileSnapshot,
        on: t.id == e.round_tee_profile_snapshot_id,
        left_join: s in HandicapSnapshot,
        on: s.round_entry_id == e.id,
        left_join: rc in RoundCompetition,
        on: rc.round_id == r.id and rc.is_primary,
        left_join: ch in CompetitionHandicap,
        on: ch.round_entry_id == e.id and ch.round_competition_id == rc.id,
        where:
          a.id == ^id and a.state == :active and
            (is_nil(a.expires_at) or a.expires_at > ^DateTime.utc_now()),
        where:
          e.registration_status in [:expected, :checked_in] and r.state != :cancelled and
            event.state in [:published, :live, :completed],
        order_by: r.id,
        select: %{
          entry: e.id,
          round: r.id,
          verification_group: role.playing_group_id,
          verification_role: role.role,
          course: c.name,
          name: fragment("? || ' ' || ?", p.first_name, p.surname),
          registration: e.registration_status,
          state: r.state,
          participation: e.participation_status,
          version: {t.id, s.updated_at},
          confirmed: s.confirmed_at,
          tee: t.tee_set_name,
          profile: t.rating_label,
          rating: t.course_rating,
          slope: t.slope_rating,
          par: t.applicable_par,
          hole: h.display_hole_number,
          position: g.starting_position,
          index: s.source_handicap_index,
          deemed: s.deemed_handicap_basis,
          course_handicap: s.course_handicap_rounded,
          allowance: rc.handicap_allowance_percent,
          playing: ch.playing_handicap
        }
    )
    |> Enum.map(&present/1)
  end

  defp present(row) do
    start = if row.hole && row.position, do: StartingPositionLabel.format(row.hole, row.position)

    editable =
      row.state in [:draft, :ready] and row.participation == :not_started and not is_nil(row.tee) and
        is_nil(row.deemed)

    Map.merge(row, %{start: start, editable: editable})
  end
end
