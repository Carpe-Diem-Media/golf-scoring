defmodule GolfScoringWeb.Player.EventPortalLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias GolfScoring.{Accounts, Repo}
  alias GolfScoring.Scoring.{CompetitionHandicap, HandicapSnapshot}
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures
  alias GolfScoringWeb.Player.Session
  alias GolfScoringWeb.StandingsFixtures, as: Staff

  test "the grant holder sees their tee and can confirm a handicap before play", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    Fixtures.set_round_state!(f.round, :draft)
    entry = hd(f.entries)
    {:ok, %{grant: grant}} = Accounts.issue_player_access(f.admin, f.event.id, entry.player_id)
    conn = conn |> init_test_session(%{}) |> Session.put_grant_id(grant.id)
    {:ok, home, html} = live(conn, "/player")
    refute html =~ "/admin"
    assert has_element?(home, "#round-details", "White")
    assert has_element?(home, "#round-details", "slope 113")
    assert has_element?(home, "#round-details", "par 72")
    refute html =~ List.last(f.entries).id
    {:ok, view, _} = live(conn, "/player/rounds/#{f.round.id}/confirm")
    {:ok, stale, _} = live(conn, "/player/rounds/#{f.round.id}/confirm")

    assert view |> form("#confirm-index", index: "12.4") |> render_submit() =~
             "Handicap Index confirmed"

    assert render_submit(stale, "confirm", %{"index" => "6.3"}) =~ "Check the index"
    snapshot = Repo.get_by!(HandicapSnapshot, round_entry_id: entry.id)
    assert Decimal.equal?(snapshot.source_handicap_index, Decimal.new("12.4"))
    assert snapshot.confirmed_by_round_entry_id == entry.id
    assert is_nil(snapshot.built_at)
    refute Repo.get_by(CompetitionHandicap, round_entry_id: entry.id)
  end

  test "confirming the prepared index preserves ready-round handicaps", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    Fixtures.set_round_state!(f.round, :ready)
    entry = hd(f.entries)
    before = Repo.get_by!(HandicapSnapshot, round_entry_id: entry.id)
    playing = Repo.get_by!(CompetitionHandicap, round_entry_id: entry.id)
    assert before.built_at
    {:ok, %{grant: grant}} = Accounts.issue_player_access(f.admin, f.event.id, entry.player_id)
    conn = conn |> init_test_session(%{}) |> Session.put_grant_id(grant.id)
    {:ok, view, _} = live(conn, "/player/rounds/#{f.round.id}/confirm")

    assert view |> form("#confirm-index", index: "10") |> render_submit() =~
             "Handicap Index confirmed"

    snapshot = Repo.get!(HandicapSnapshot, before.id)
    assert snapshot.confirmed_by_round_entry_id == entry.id
    assert is_nil(snapshot.confirmed_by_staff_user_id)
    assert snapshot.built_at == before.built_at
    assert snapshot.course_handicap_rounded == before.course_handicap_rounded
    assert snapshot.basis_source == before.basis_source
    assert Repo.get!(CompetitionHandicap, playing.id).playing_handicap == playing.playing_handicap
  end

  test "another round, scoring opening and revocation deny stale confirmation", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    Fixtures.set_round_state!(f.round, :draft)
    entry = hd(f.entries)
    {:ok, %{grant: grant}} = Accounts.issue_player_access(f.admin, f.event.id, entry.player_id)
    conn = conn |> init_test_session(%{}) |> Session.put_grant_id(grant.id)
    other = Fixtures.setup_submit_fixture!(2)
    {:ok, _, denied} = live(conn, "/player/rounds/#{other.round.id}/confirm")
    assert denied =~ "Round details are unavailable"
    {:ok, view, _} = live(conn, "/player/rounds/#{f.round.id}/confirm")
    Fixtures.set_round_state!(f.round, :scoring_open)
    render_submit(view, "confirm", %{"index" => "4.2"})
    refute has_element?(view, "#confirm-index")
    Fixtures.set_round_state!(f.round, :draft)
    {:ok, _} = Accounts.revoke_player_access(f.admin, f.event.id, entry.player_id)
    assert render_submit(view, "confirm", %{"index" => "2.1"}) =~ "Round details are unavailable"

    assert Decimal.equal?(
             Repo.get_by!(HandicapSnapshot, round_entry_id: entry.id).source_handicap_index,
             Decimal.new("10")
           )
  end
end
