defmodule GolfScoringWeb.Security.MysteryPrivacyTest do
  use GolfScoringWeb.ConnCase, async: false
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import GolfScoringWeb.StandingsFixtures
  alias GolfScoring.Accounts
  alias GolfScoringWeb.Player.Session

  test "a scorer's accepted hole cannot disclose the hidden rule or move cached Mystery rows", %{
    conn: conn
  } do
    %{fixture: f} = setup_fixture(:both)
    path = "/admin/events/#{f.event.id}/rounds/#{f.round.id}/leaderboard"

    {:ok, %{grant: grant}} =
      Accounts.issue_player_access(f.admin, f.event.id, hd(f.entries).player_id)

    player = conn |> init_test_session(%{}) |> Session.put_grant_id(grant.id)

    for visitor <- [conn, player] do
      assert redirected_to(get(visitor, path)) == "/admin/sign-in"
    end

    {:ok, staff, _} = live(authenticate(conn, f.admin.email), path)
    assert has_element?(staff, "#mystery-pending")
    before = assigns_for(staff).board
    assert Enum.sort(Map.keys(before)) == [:mystery, :official?, :pending_message, :standard]
    table = render(element(staff, "#mystery-standings"))

    modules = [Phoenix.Logger, Phoenix.LiveView.Logger]
    previous = Logger.get_module_level(modules)
    Logger.put_module_level(modules, :debug)

    on_exit(fn ->
      Logger.delete_module_level(modules)
      for {module, level} <- previous, do: Logger.put_module_level(module, level)
    end)

    logs =
      capture_log(fn ->
        scorecard =
          "/player/events/#{f.event.id}/rounds/#{f.round.id}/groups/#{f.group.id}/scorecard"

        {:ok, view, html} = live(player, scorecard)
        assert_private(html, f)
        initial = queue(view, f)
        render_hook(view, "submit_queued_hole", %{"command" => command(f)})
        %{proxy: {ref, _, _}} = view
        assert_receive {^ref, {:reply, reply}}
        assert reply.status == :accepted
        assert Enum.sort(Map.keys(reply)) == [:receipt, :status]
        assert_private(Jason.encode!(reply), f)
        assert_private(render(view), f)
        assert queue(view, f) == %{initial | "revision" => 1}

        html = render_click(staff, "refresh")
        refute html =~ f.rule.id
        assert render(element(staff, "#mystery-standings")) == table
        after_score = assigns_for(staff).board
        refute after_score.standard == before.standard
        assert after_score == %{before | standard: after_score.standard}
      end)

    unless logs =~ "submit_queued_hole" and logs =~ "/scorecard",
      do: flunk("missing request or LiveView event logs")

    assert_private(logs, f)
  end

  defp assigns_for(view), do: :sys.get_state(view.pid).socket.assigns

  defp queue(view, f) do
    assigns = assigns_for(view)
    assert_private(inspect(assigns.scorecard_data, limit: :infinity), f)
    assert_private(assigns.offline_projection, f)
    projection = Jason.decode!(assigns.offline_projection)

    assert Enum.sort(Map.keys(projection)) ==
             ~w(active_round_entry_ids assignment revision route scope)

    for hole <- projection["route"] do
      assert Enum.sort(Map.keys(hole)) == ~w(display_hole_number id players)

      for player <- hole["players"] do
        assert Enum.sort(Map.keys(player)) ==
                 ~w(distance_m handicap_strokes_label par round_entry_id stroke_index)
      end
    end

    assert length(projection["route"]) == 18
    projection
  end

  defp assert_private(text, f) do
    if String.contains?(text, [f.rule.id, f.mystery.id]) or
         Regex.match?(
           ~r/mystery|\bboth\b|\bworst\b|subtotal|tie_break|contribution|\b(?:rank|delta|total|position)\b|rank_delta|rank_position/i,
           text
         ),
       do: flunk("hidden scoring data in player output or request log")
  end

  defp command(f) do
    %{
      "client_submission_id" => Ecto.UUID.generate(),
      "playing_group_id" => f.group.id,
      "round_hole_id" => f.start_hole.id,
      "expected_group_score_revision" => "0",
      "role_assignment_version" => "1",
      "captured_at" => DateTime.to_iso8601(DateTime.utc_now()),
      "results" =>
        Enum.map(f.entries, fn entry ->
          %{
            "round_entry_id" => entry.id,
            "outcome" => "holed_out",
            "gross_strokes" => "4",
            "strokes_taken" => ""
          }
        end)
    }
  end
end
