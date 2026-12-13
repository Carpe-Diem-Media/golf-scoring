defmodule GolfScoringWeb.Admin.OrganiserJourneyTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Accounts.StaffUser
  alias GolfScoring.Repo

  @moduletag :browser_integration
  @tag timeout: 180_000
  test "an eight-player event runs from organiser sign-in through official results and completion" do
    owner = Sandbox.start_owner!(Repo, shared: true, isolation: "REPEATABLE READ")
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    GolfScoring.TestDatabase.verify_identity!()

    email = "pilot-#{Ecto.UUID.generate()}@example.com"
    password = Base.url_encode64(:crypto.strong_rand_bytes(24))

    admin =
      StaffUser
      |> Ash.Changeset.for_create(:provision_staff_user, %{
        email: email,
        password: password,
        password_confirmation: password
      })
      |> Ash.create!(authorize?: false)

    Repo.query!("UPDATE staff_users SET system_admin = TRUE WHERE id = $1", [
      Ecto.UUID.dump!(admin.id)
    ])

    server =
      start_supervised!(
        {Bandit,
         plug: GolfScoringWeb.Endpoint,
         scheme: :http,
         ip: {127, 0, 0, 1},
         port: 0,
         startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    {output, status} =
      System.cmd("node", ["test/browser/organiser_journey.js"],
        env: [
          {"PILOT_BASE", "http://localhost:#{port}"},
          {"PILOT_EMAIL", email},
          {"PILOT_PASSWORD", password}
        ],
        stderr_to_stdout: true
      )

    assert status == 0, output
  end
end
