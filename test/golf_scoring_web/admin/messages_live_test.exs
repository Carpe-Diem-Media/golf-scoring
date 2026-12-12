defmodule GolfScoringWeb.Admin.MessagesLiveTest do
  use GolfScoringWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Ecto.Query
  alias GolfScoring.{Communications, Repo}
  alias GolfScoring.Communications.{EventMessage, MessageDelivery, MessageDispatch}
  alias GolfScoring.Communications.Workers.ReconcileDeliveries
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures
  alias GolfScoringWeb.StandingsFixtures, as: Staff

  setup %{conn: conn} do
    f = Staff.sandbox_fixture!(:standard)
    %{conn: Staff.authenticate(conn, f.admin.email), f: f}
  end

  test "event admin authors a plain-text draft with an explicit audience", %{conn: conn, f: f} do
    {:ok, view, _} = live(conn, path(f))

    assert view
           |> form("#message-form",
             message: %{
               body: "Lunch at the clubhouse",
               trigger: "manual",
               audience: "all_event_players"
             }
           )
           |> render_submit() =~ "Lunch at the clubhouse"

    assert has_element?(view, "#messages", "Draft")
  end

  test "a confirmed event send has one audited occurrence, even after a duplicate submit", %{
    conn: conn,
    f: f
  } do
    Staff.role!(f, "competition_manager", "active")
    {:ok, view, _} = live(conn, path(f))
    create(view)
    click(view, "arm")
    click(view, "prepare")
    assert has_element?(view, "#confirm-send", "All event players")
    confirm = form(view, "#confirm-send")
    dom = view |> render() |> LazyHTML.from_fragment()

    params =
      for name <- ["message_id", "key"], into: %{} do
        [value] =
          dom
          |> LazyHTML.query("#confirm-send input[name=#{name}]")
          |> LazyHTML.attribute("value")

        {name, value}
      end

    assert render_submit(confirm) =~ "Dispatch recorded"
    render_submit(view, "send", params)
    [d] = history(f)
    assert has_element?(view, "#dispatch-#{d.id}", d.trigger_identity)
    assert has_element?(view, "#dispatch-#{d.id}", "2 pending")

    assert [[1]] =
             Repo.query!(
               "SELECT count(*) FROM audit_events WHERE action='trigger_manual_dispatch' AND target_id=$1",
               [Staff.uuid(d.id)]
             ).rows

    {:ok, _} = Communications.deliver_in_app(d.id)
    click(view, "refresh")
    assert has_element?(view, "#dispatch-#{d.id}", "2 delivered")
    click(view, "close")
    refute has_element?(view, "[phx-click=prepare]")
  end

  test "authoring rejects markup and forged selections before dispatch", %{conn: conn, f: f} do
    {:ok, view, _} = live(conn, path(f))
    assert create(view, %{body: "<script>alert(1)</script>"}) =~ "No change made"

    render_submit(view, "create", %{
      "message" => %{
        "body" => "Bad audience",
        "audience" => "side:#{Ecto.UUID.generate()}",
        "trigger" => "manual",
        "acknowledgement" => "none"
      }
    })

    assert Repo.all(from m in EventMessage, where: m.event_id == ^f.event.id) == []
    refute has_element?(view, "#messages script")
  end

  test "foreign message IDs and stale or unauthorized roles cannot manage event messages", %{
    conn: conn,
    f: f
  } do
    {:ok, view, _} = live(conn, path(f))
    create(view)
    m = Repo.get_by!(EventMessage, event_id: f.event.id)
    other = PaperRecoveryFixtures.setup_submit_fixture!(2)

    {:ok, foreign} =
      Communications.create_event_message(other.admin, other.event.id, %{
        body: "Private update",
        channels: [:in_app],
        audience: :all_event_players,
        trigger: :manual
      })

    {:ok, _, denied} = live(conn, path(other))
    assert denied =~ "Messages are unavailable"
    refute render_click(view, "arm", %{"message_id" => foreign.id}) =~ foreign.body
    assert Repo.reload!(foreign).state == :draft
    Staff.role!(f, "event_admin", "revoked")
    assert click(view, "arm") =~ "Messages are unavailable"
    refute has_element?(view, "#messages")
    assert Repo.reload!(m).state == :draft

    for role <- ["registration_staff", "scoring_support"] do
      Staff.role!(f, role, "active")
      {:ok, _, html} = live(conn, path(f))
      refute html =~ m.body
      assert html =~ "Messages are unavailable"
    end
  end

  test "progress selection creates one group occurrence when a receipt is replayed", %{
    conn: conn,
    f: f
  } do
    {:ok, view, _} = live(conn, path(f))
    create(view, %{trigger: "holes_completed:1"})
    click(view, "arm")
    {:ok, receipt} = Staff.submit(f, f.group, f.entries, hd(f.route), 0)
    {:ok, _} = Communications.trigger_workflow_dispatch({:hole_submission, receipt.id})
    click(view, "refresh")
    [d] = history(f)
    assert has_element?(view, "#dispatch-#{d.id}", "holes_completed:#{f.group.id}:1")
  end

  test "future schedules wait for the worker and dispatch only once", %{conn: conn, f: f} do
    {:ok, view, _} = live(conn, path(f))
    create(view, %{trigger: "scheduled_time"})

    schedule = fn at ->
      view
      |> form("form[phx-submit=schedule]", time: Calendar.strftime(at, "%Y-%m-%dT%H:%M"))
      |> render_submit()
    end

    assert schedule.(DateTime.add(DateTime.utc_now(), -3600)) =~ "future time"
    assert schedule.(DateTime.add(DateTime.utc_now(), 3600)) =~ "Scheduled for"
    ReconcileDeliveries.dispatch_due()
    assert history(f) == []

    Repo.update_all(from(m in EventMessage, where: m.event_id == ^f.event.id),
      set: [scheduled_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    ReconcileDeliveries.dispatch_due()
    ReconcileDeliveries.dispatch_due()
    assert [%{trigger_identity: "scheduled_time:" <> _}] = history(f)
  end

  test "an empty scheduled audience is visible across visits until a retry succeeds", %{
    conn: conn,
    f: f
  } do
    entry = hd(f.entries)

    {:ok, draft} =
      Communications.create_event_message(f.admin, f.event.id, %{
        trigger: :scheduled_time,
        audience: :specific_player,
        audience_id: entry.player_id,
        channels: [:in_app],
        body: "Check in at the clubhouse"
      })

    {:ok, _} =
      Communications.schedule_event_message(
        f.admin,
        draft,
        DateTime.add(DateTime.utc_now(), 3600)
      )

    Repo.update_all(from(m in EventMessage, where: m.id == ^draft.id),
      set: [scheduled_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    change_status = fn status ->
      Repo.query!("UPDATE round_entries SET registration_status=$1 WHERE id=$2", [
        status,
        Staff.uuid(entry.id)
      ])
    end

    change_status.("no_show")

    assert {:error, :empty_audience} in ReconcileDeliveries.dispatch_due()
    assert {:error, :empty_audience} = Communications.trigger_scheduled_dispatch(draft.id)

    assert history(f) == []
    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#message-#{draft.id}", "No eligible recipients")
    assert has_element?(view, "#message-#{draft.id}", "15 seconds")

    assert [[1]] =
             Repo.query!(
               "SELECT count(*) FROM audit_events WHERE target_id=$1 AND action='scheduled_audience_empty'",
               [Staff.uuid(draft.id)]
             ).rows

    change_status.("checked_in")
    ReconcileDeliveries.dispatch_due()
    click(view, "refresh")
    refute has_element?(view, "#message-#{draft.id}", "No eligible recipients")
    assert [_] = history(f)
  end

  test "delivery attempts and next retry are visible without exposing recipient identifiers", %{
    conn: conn,
    f: f
  } do
    {:ok, m} =
      Communications.create_event_message(f.admin, f.event.id, %{
        body: "Morning update",
        channels: [:email],
        audience: :all_event_players,
        trigger: :manual
      })

    {:ok, armed} = Communications.arm_event_message(f.admin, m)
    {:ok, d} = Communications.trigger_manual_dispatch(f.admin, armed, Ecto.UUID.generate())

    Repo.update_all(from(l in MessageDelivery, where: l.message_dispatch_id == ^d.id),
      set: [attempt_count: 2, next_attempt_at: DateTime.add(DateTime.utc_now(), 3600)]
    )

    {:ok, view, _} = live(conn, path(f))
    assert has_element?(view, "#messages", "attempts: 2")
    assert has_element?(view, "#messages", "Next attempt")
    refute render(element(view, "#messages")) =~ "player:"
  end

  test "an organiser sees a committed in-app notice after background delivery", %{
    conn: conn,
    f: f
  } do
    {:ok, view, _} = live(conn, path(f))
    create(view, %{audience: "organisers"})
    click(view, "arm")
    click(view, "prepare")
    view |> form("#confirm-send") |> render_submit()
    refute has_element?(view, "#organiser-notices")
    ReconcileDeliveries.deliver_local()
    click(view, "refresh")
    assert has_element?(view, "#organiser-notices", "Lunch at the clubhouse")
  end

  defp create(view, overrides \\ %{}) do
    attrs =
      Map.merge(
        %{body: "Lunch at the clubhouse", trigger: "manual", audience: "all_event_players"},
        overrides
      )

    view |> form("#message-form", message: attrs) |> render_submit()
  end

  defp click(view, action), do: view |> element("[phx-click=#{action}]") |> render_click()

  defp history(f),
    do:
      Repo.all(
        from d in MessageDispatch,
          join: m in EventMessage,
          on: m.id == d.event_message_id,
          where: m.event_id == ^f.event.id
      )

  defp path(f), do: "/admin/events/#{f.event.id}/messages"
end
