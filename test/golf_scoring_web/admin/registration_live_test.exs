defmodule GolfScoringWeb.Admin.RegistrationLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias GolfScoring.{Accounts, Competition, Repo}
  alias GolfScoring.Accounts.PlayerAccessGrant
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures, as: Fixtures
  alias GolfScoringWeb.StandingsFixtures, as: Staff

  test "registration staff check in a player without manager controls", %{conn: conn} do
    %{fixture: f} = Staff.setup_fixture()
    Staff.role!(f, "registration_staff", "active")
    conn = Staff.authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, path(f))
    entry = hd(f.entries)
    refute has_element?(view, "#add-player")
    view |> element("#entry-#{entry.id} [phx-click=check_in]") |> render_click()
    assert has_element?(view, "#entry-#{entry.id}", "Checked in")
  end

  test "managers add new players and cannot enter a player twice", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    Fixtures.set_round_state!(f.round, :draft)
    {:ok, view, _} = live(Staff.authenticate(conn, f.admin.email), path(f))

    assert view
           |> form("#add-player", player: %{first_name: "Sam", surname: "Links"})
           |> render_submit() =~ "Sam Links"

    entry = hd(f.entries)
    view |> form("#add-existing", player: %{player_id: entry.player_id}) |> render_submit()
    assert element(view, "#registration [role=status]") |> render() =~ "already entered"
    assert length(Repo.all_by(Competition.RoundEntry, round_id: f.round.id)) == 3
  end

  test "matching names retain their entry references during a roster search", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    Fixtures.set_round_state!(f.round, :draft)
    {:ok, view, _} = live(Staff.authenticate(conn, f.admin.email), path(f))

    for _ <- 1..2 do
      view
      |> form("#add-player", player: %{first_name: "Sam", surname: "Links"})
      |> render_submit()
    end

    rows = Competition.Registration.load(f.admin, f.event.id, f.round.id).rows
    matches = Enum.filter(rows, &String.starts_with?(&1.name, "Sam Links"))
    assert length(matches) == 2

    for row <- matches do
      label = Competition.EntryNames.label("Sam Links", row.entry.id)
      render_change(view, "search", %{"search" => label})
      assert has_element?(view, "#entry-#{row.entry.id} h2", label)
    end
  end

  test "registration hides invitation actions before publication and rejects direct requests", %{
    conn: conn
  } do
    f = Staff.sandbox_fixture!(:standard)
    Repo.update!(Ecto.Changeset.change(f.event, state: :draft))
    conn = Staff.authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#registration", "Publish the event")
    refute has_element?(view, "form[id^=access-]")
    entry = hd(f.entries)

    result =
      post(conn, path(f) <> "/access", %{
        "entry" => entry.id,
        "grant" => Competition.Registration.grant_version(nil)
      })

    assert redirected_to(result) == path(f)
    refute Repo.get_by(PlayerAccessGrant, event_id: f.event.id, player_id: entry.player_id)
  end

  test "registration can issue and reissue once but cannot revoke or add by forging events", %{
    conn: conn
  } do
    f = Staff.sandbox_fixture!(:standard)
    Fixtures.set_round_state!(f.round, :draft)
    Staff.role!(f, "registration_staff", "active")
    conn = Staff.authenticate(conn, f.admin.email)
    {:ok, view, _} = live(conn, path(f))
    entry = hd(f.entries)
    id = "#access-#{entry.id}"
    issued = view |> form(id) |> submit_form(conn)
    assert get_resp_header(issued, "cache-control") == ["no-store"]

    [link] =
      issued
      |> html_response(200)
      |> LazyHTML.from_document()
      |> LazyHTML.query("#player-link")
      |> LazyHTML.attribute("value")

    assert URI.parse(link).path == "/player/access"
    %{"token" => token} = URI.decode_query(URI.parse(link).query)
    assert {:ok, old} = Accounts.PlayerAccessExchange.exchange(token)
    {:ok, view, html} = live(conn, path(f))
    refute html =~ token
    refute html =~ old.id
    refute has_element?(view, "[phx-click=revoke]")
    render_click(view, "revoke", %{"id" => entry.id})
    assert Repo.get!(PlayerAccessGrant, old.id).state == :active
    render_submit(view, "add", %{"player" => %{"first_name" => "Forged", "surname" => "Player"}})
    refute Repo.get_by(Competition.Player, first_name: "Forged", surname: "Player")
    replacement = view |> form(id) |> submit_form(conn)
    assert html_response(replacement, 200) =~ "Copy this private link"

    assert {:error, :stale_grant} =
             Accounts.reissue_player_access(f.admin, f.event.id, entry.player_id, old.id)

    assert {:error, :invalid_credentials} = Accounts.PlayerAccessExchange.exchange(token)
    assert redirected_to(view |> form(id) |> submit_form(conn)) == path(f)
    Staff.role!(f, "event_admin", "active")
    {:ok, manager, _} = live(conn, path(f))
    manager |> element("#entry-#{entry.id} [phx-click=revoke]") |> render_click()

    refute Repo.get_by(PlayerAccessGrant,
             event_id: f.event.id,
             player_id: entry.player_id,
             state: :active
           )
  end

  test "a different event or revoked role cannot read the roster or issue access", %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    other = Fixtures.setup_submit_fixture!(2)
    conn = Staff.authenticate(conn, f.admin.email)
    {:ok, _, html} = live(conn, path(other))
    assert html =~ "Registration is unavailable"
    {:ok, view, _} = live(conn, path(f))
    entry = hd(f.entries)
    result = post(conn, path(f) <> "/access", %{"entry" => hd(other.entries).id, "grant" => ""})
    assert redirected_to(result) == path(f)
    Staff.role!(f, "event_admin", "revoked")
    assert redirected_to(view |> form("#access-#{entry.id}") |> submit_form(conn)) == path(f)
    refute Repo.get_by(PlayerAccessGrant, event_id: f.event.id, player_id: entry.player_id)
    assert render_change(view, "search", %{"search" => ""}) =~ "Registration is unavailable"
  end

  defp path(f), do: "/admin/events/#{f.event.id}/rounds/#{f.round.id}/registration"
end
