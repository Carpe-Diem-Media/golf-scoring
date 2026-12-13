defmodule GolfScoringWeb.Player.EventPortalLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias GolfScoring.{Accounts, Competition, Repo, Scoring}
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

  test "private links lead each reviewer to the scores they may verify", %{conn: conn} do
    f = verification_fixture!()
    [scorer, verifier, _] = f.entries
    scorer_result = result_id(scorer)
    verifier_result = result_id(verifier)
    view = open_verification(conn, f, scorer)
    refute has_element?(view, "#verify-#{scorer_result}")
    assert render_hook(view, "verify", %{"id" => scorer_result}) =~ "not available to verify"
    assert view |> element("#verify-#{verifier_result}") |> render_click() =~ "Verified"

    Fixtures.set_round_state!(f.round, :scoring_closed)
    view = open_verification(conn, f, verifier)
    refute has_element?(view, "#verify-#{verifier_result}")
    assert view |> element("#verify-#{scorer_result}") |> render_click() =~ "Verified"
  end

  test "handover moves the portal link and denies the previous verifier's saved route", %{
    conn: conn
  } do
    f = verification_fixture!()
    [_, verifier, other] = f.entries
    previous = player_session(conn, f, verifier)
    replacement = player_session(conn, f, other)
    selector = "#verify-round-#{f.round.id}"
    {:ok, home, _} = live(replacement, "/player")
    refute has_element?(home, selector)
    {:ok, old_home, _} = live(previous, "/player")
    assert has_element?(old_home, selector)

    {:ok, _} =
      Competition.handover_designated_verifier(
        f.admin,
        f.event.id,
        f.round.id,
        f.group.id,
        other.id
      )

    {:ok, denied} =
      old_home
      |> element(selector)
      |> render_click()
      |> follow_redirect(previous, verification_path(f))

    assert html_response(denied, 200) =~ "Verification unavailable"
    {:ok, refreshed, _} = live(previous, "/player")
    refute has_element?(refreshed, selector)
    {:ok, current, _} = live(replacement, "/player")
    assert has_element?(current, selector)
  end

  defp verification_fixture! do
    f = Staff.sandbox_fixture!(:group_support)
    [_, verifier, _] = f.entries
    Fixtures.set_round_state!(f.round, :draft)

    {:ok, _} =
      Competition.assign_designated_verifier(
        f.admin,
        f.event.id,
        f.round.id,
        f.group.id,
        verifier.id
      )

    Fixtures.set_round_state!(f.round, :scoring_open)
    Staff.submit(f, f.group, f.entries, f.start_hole, 0)
    f
  end

  defp result_id(entry) do
    card = Repo.get_by!(Scoring.Scorecard, round_entry_id: entry.id)
    Repo.get_by!(Scoring.HoleResult, scorecard_id: card.id).id
  end

  defp player_session(conn, f, entry) do
    {:ok, %{token: token}} = Accounts.issue_player_access(f.admin, f.event.id, entry.player_id)
    response = get(conn, "/player/access?token=#{URI.encode(token)}")
    assert redirected_to(response) == "/player"
    recycle(response)
  end

  defp verification_path(f),
    do: "/player/events/#{f.event.id}/rounds/#{f.round.id}/groups/#{f.group.id}/verify"

  defp open_verification(conn, f, entry) do
    session = player_session(conn, f, entry)
    {:ok, home, _} = live(session, "/player")

    {:ok, response} =
      home
      |> element("#verify-round-#{f.round.id}")
      |> render_click()
      |> follow_redirect(session, verification_path(f))

    {:ok, view, _} = live(response)
    view
  end
end
