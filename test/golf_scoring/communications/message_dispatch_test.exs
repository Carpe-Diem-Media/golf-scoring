defmodule GolfScoring.Communications.MessageDispatchTest do
  use ExUnit.Case, async: false
  import Ecto.Query
  alias Ecto.Adapters.SQL.Sandbox
  alias GolfScoring.Communications
  alias GolfScoring.Communications.{MessageDelivery, MessageDispatch}
  alias GolfScoring.Competition
  alias GolfScoring.Repo
  alias GolfScoring.Scoring
  alias GolfScoring.Scoring.Services.PaperRecoveryFixtures
  alias GolfScoringWeb.StandingsFixtures

  setup context do
    if context[:connections] do
      %{f: StandingsFixtures.setup_fixture(:both).fixture}
    else
      owner = Sandbox.start_owner!(Repo, shared: true)
      on_exit(fn -> Sandbox.stop_owner(owner) end)
      %{f: PaperRecoveryFixtures.setup_shotgun_fixture!(18)}
    end
  end

  test "manual retry returns the same dispatch and its original recipient/channel set", %{f: f} do
    assert {:ok, draft} =
             Communications.create_event_message(f.admin, f.event.id, %{
               body: "Lunch at the clubhouse",
               trigger: :manual,
               audience: :all_event_players,
               channels: [:in_app, :email]
             })

    assert {:ok, message} = Communications.arm_event_message(f.admin, draft)
    key = Ecto.UUID.generate()
    assert {:ok, dispatch} = Communications.trigger_manual_dispatch(f.admin, message, key)
    assert {:ok, retry} = Communications.trigger_manual_dispatch(f.admin, message, key)
    assert retry.id == dispatch.id

    assert Repo.aggregate(
             from(d in MessageDispatch, where: d.event_message_id == ^message.id),
             :count
           ) == 1

    assert Repo.aggregate(
             from(d in MessageDelivery, where: d.message_dispatch_id == ^dispatch.id),
             :count
           ) == 4

    assert {:ok, other} =
             Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())

    refute other.id == dispatch.id

    assert [[2]] =
             Repo.query!(
               "SELECT count(*) FROM audit_events WHERE action='trigger_manual_dispatch' AND context->>'event_message_id'=$1",
               [message.id]
             ).rows

    for sql <- [
          "INSERT INTO message_dispatches (event_message_id, trigger_identity) SELECT event_message_id, trigger_identity FROM message_dispatches WHERE id=$1",
          "INSERT INTO message_deliveries (message_dispatch_id,recipient_identity,channel) SELECT message_dispatch_id,recipient_identity,channel FROM message_deliveries WHERE message_dispatch_id=$1 LIMIT 1"
        ] do
      assert {:error, %Postgrex.Error{postgres: %{code: :unique_violation}}} =
               Repo.query(sql, [Ecto.UUID.dump!(dispatch.id)], mode: :savepoint)
    end
  end

  test "the shotgun route, progress and final hole use separate repeatable identities", %{f: f} do
    messages =
      for {trigger, params} <- [
            hole_completed: %{round_hole_id: f.start_hole.id},
            next_hole_ready: %{round_hole_id: hd(f.route).id},
            holes_completed: %{milestone: 1},
            holes_remaining: %{milestone: 0},
            round_completed: %{}
          ],
          into: %{} do
        {trigger, arm!(f, trigger, params)}
      end

    first = command(f, f.start_hole, 0)
    assert {:ok, receipt} = Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, first)
    assert {:ok, replay} = Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, first)
    assert replay.id == receipt.id

    assert identities(messages.hole_completed) == [
             "hole_completed:#{f.group.id}:#{f.start_hole.id}"
           ]

    assert identities(messages.next_hole_ready) == [
             "next_hole_ready:#{f.group.id}:#{hd(f.route).id}"
           ]

    assert identities(messages.holes_completed) == ["holes_completed:#{f.group.id}:1"]
    assert identities(messages.holes_remaining) == []
    assert identities(messages.round_completed) == []

    later = arm!(f, :holes_completed, %{milestone: 1})

    assert {:ok, results} =
             Communications.trigger_workflow_dispatch({:hole_submission, receipt.id})

    assert length(results) == 3
    assert identities(later) == []

    for {hole, index} <- Enum.with_index(Enum.take(f.route, 17), 1) do
      assert {:ok, _} =
               Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, command(f, hole, index))
    end

    assert identities(messages.holes_remaining) == ["holes_remaining:#{f.group.id}:0"]
    assert identities(messages.round_completed) == ["round_completed:#{f.group.id}:#{f.round.id}"]
  end

  test "scheduled messages respect the due time, cancellation and terminal states", %{f: f} do
    draft =
      draft!(f, :scheduled_time, %{
        audience: :specific_player,
        audience_id: hd(f.entries).player_id
      })

    assert {:error, _} = Communications.arm_event_message(f.admin, draft)

    assert {:error, _} =
             Communications.schedule_event_message(
               f.admin,
               draft,
               DateTime.add(DateTime.utc_now(), -60)
             )

    assert {:ok, scheduled} =
             Communications.schedule_event_message(
               f.admin,
               draft,
               DateTime.add(DateTime.utc_now(), 60)
             )

    assert {:error, :not_due} = Communications.trigger_scheduled_dispatch(scheduled.id)

    Repo.query!(
      "UPDATE event_messages SET scheduled_at=now() - interval '1 minute' WHERE id=$1",
      [Ecto.UUID.dump!(scheduled.id)]
    )

    assert {:ok, dispatch} = Communications.trigger_scheduled_dispatch(scheduled.id)
    assert {:ok, retry} = Communications.trigger_scheduled_dispatch(scheduled.id)
    assert dispatch.id == retry.id
    assert [%{recipient_identity: identity, state: :pending}] = deliveries(dispatch)
    assert identity == "player:#{hd(f.entries).player_id}"
    assert {:ok, _} = Communications.close_event_message(f.admin, scheduled)
    assert {:error, _} = Communications.trigger_scheduled_dispatch(scheduled.id)
    assert {:error, _} = Communications.cancel_event_message(f.admin, scheduled)
    message = arm!(f, :manual, %{audience: :all_event_players})
    assert {:ok, _} = Communications.cancel_event_message(f.admin, message)

    assert {:error, _} =
             Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())
  end

  test "a cancelled event cannot create future scheduled dispatches", %{f: f} do
    draft = draft!(f, :scheduled_time, %{audience: :all_event_players})

    assert {:ok, scheduled} =
             Communications.schedule_event_message(
               f.admin,
               draft,
               DateTime.add(DateTime.utc_now(), 60)
             )

    assert {:ok, _} = Competition.cancel_event(f.event, actor: f.admin)

    Repo.query!(
      "UPDATE event_messages SET scheduled_at=now() - interval '1 minute' WHERE id=$1",
      [Ecto.UUID.dump!(scheduled.id)]
    )

    assert {:error, :inactive_event} = Communications.trigger_scheduled_dispatch(scheduled.id)
    assert identities(scheduled) == []
  end

  test "an event-wide notice includes eligible players outside the associated round", %{f: f} do
    other = Competition.create_round!(f.event.id, f.course.id, actor: f.admin)
    message = arm!(f, :manual, %{audience: :all_event_players, round_id: other.id})

    assert {:ok, dispatch} =
             Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())

    assert Enum.sort(Enum.map(deliveries(dispatch), & &1.recipient_identity)) ==
             Enum.sort(Enum.map(f.entries, &"player:#{&1.player_id}"))
  end

  test "rejects unsafe content, simulated arrival, wrong scope and revoked staff", %{f: f} do
    attrs = %{trigger: :manual, audience: :all_event_players, channels: [:in_app], body: "Notice"}

    for invalid <- [
          %{body: "<b>Lunch</b>"},
          %{trigger: :physical_hole_reached},
          %{channels: [:sms]},
          %{audience: :organisers, audience_id: f.admin.id},
          %{audience: :specific_player, audience_id: Ecto.UUID.generate()},
          %{trigger: :holes_remaining, milestone: 18, round_id: f.round.id}
        ] do
      assert {:error, _} =
               Communications.create_event_message(f.admin, f.event.id, Map.merge(attrs, invalid))
    end

    assert {:error, _} =
             Communications.trigger_workflow_dispatch({:hole_submission, Ecto.UUID.generate()})

    message = arm!(f, :manual, %{audience: :all_event_players})
    assert {:error, _} = Ash.update(message, %{}, action: :close, actor: f.admin)
    StandingsFixtures.role!(f, "scoring_support", "active")

    assert {:error, :forbidden} =
             Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())

    StandingsFixtures.role!(f, "competition_manager", "active")

    assert {:ok, _} =
             Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())

    StandingsFixtures.role!(f, "competition_manager", "revoked")
    assert {:error, :forbidden} = Communications.create_event_message(f.admin, f.event.id, attrs)
  end

  test "organiser notices use current active event admins and competition managers only", %{f: f} do
    other = PaperRecoveryFixtures.setup_submit_fixture!(2)
    message = arm!(f, :manual, %{audience: :organisers})

    send_notice = fn ->
      assert {:ok, dispatch} =
               Communications.trigger_manual_dispatch(f.admin, message, Ecto.UUID.generate())

      dispatch |> deliveries() |> Enum.map(& &1.recipient_identity) |> Enum.sort()
    end

    admin = "staff:#{f.admin.id}"
    assert send_notice.() == [admin]

    for staff <- [other.admin, f.admin] do
      assert {:ok, _} =
               GolfScoring.Accounts.assign_event_staff_role(
                 %{event_id: f.event.id, staff_user_id: staff.id, role: :competition_manager},
                 actor: f.admin
               )
    end

    assert send_notice.() == Enum.sort([admin, "staff:#{other.admin.id}"])

    for {role, status} <- [{"scoring_support", "active"}, {"competition_manager", "revoked"}] do
      StandingsFixtures.role!(%{f | admin: other.admin}, role, status)
      assert send_notice.() == [admin]
    end

    StandingsFixtures.role!(%{f | admin: other.admin}, "competition_manager", "active")

    Repo.query!("UPDATE staff_users SET status='suspended' WHERE id=$1::uuid", [
      Ecto.UUID.dump!(other.admin.id)
    ])

    assert send_notice.() == [admin]
  end

  test "an authorised sender cannot substitute another event or its players", %{f: f} do
    other = PaperRecoveryFixtures.setup_submit_fixture!(2)
    message = arm!(other, :manual, %{audience: :all_event_players})
    forged = %{message | event_id: f.event.id}

    assert {:error, :invalid_scope} =
             Communications.trigger_manual_dispatch(f.admin, forged, Ecto.UUID.generate())

    attrs = %{
      trigger: :manual,
      audience: :specific_player,
      audience_id: hd(other.entries).player_id,
      channels: [:in_app],
      body: "Notice"
    }

    assert {:error, :invalid_definition} =
             Communications.create_event_message(
               f.admin,
               f.event.id,
               Map.put(attrs, "event_id", other.event.id)
             )

    assert identities(message) == []
  end

  test "an intent write failure leaves scoring committed and replay restores the entire dispatch",
       %{f: f} do
    message = arm!(f, :holes_completed, %{milestone: 1})

    Repo.query!("""
    CREATE FUNCTION pg_temp.fail_delivery() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      RAISE EXCEPTION 'simulated delivery storage failure';
    END $$
    """)

    Repo.query!(
      "CREATE TRIGGER gls48_delivery_failure BEFORE INSERT ON message_deliveries FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_delivery()"
    )

    first = command(f, f.start_hole, 0)

    assert ExUnit.CaptureLog.capture_log(fn ->
             assert {:ok, _} = Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, first)
           end) =~ "Message dispatch failed"

    assert identities(message) == []

    assert Repo.aggregate(from(h in Scoring.HoleResult, where: h.round_id == ^f.round.id), :count) ==
             2

    Repo.query!("DROP TRIGGER gls48_delivery_failure ON message_deliveries")
    assert {:ok, _} = Scoring.submit_group_hole(f.admin, f.event.id, f.round.id, first)
    assert [_] = identities(message)

    assert Repo.aggregate(
             from(h in Scoring.HoleSubmission, where: h.round_id == ^f.round.id),
             :count
           ) == 1
  end

  @tag :connections
  test "in-app delivery does not contend with scoring for the armed message lock", %{f: f} do
    message = arm!(f, :holes_completed, %{milestone: 1})
    cleanup_after_test(message)
    {:ok, receipt} = StandingsFixtures.submit(f, f.group, f.entries, f.start_hole, 0)

    assert {:ok, {:ok, %{state: :completed}}} =
             Repo.transaction(fn ->
               assert {:ok, [dispatch]} =
                        Communications.trigger_workflow_dispatch({:hole_submission, receipt.id})

               Task.async(fn ->
                 Sandbox.unboxed_run(Repo, fn ->
                   {:ok, result} =
                     Repo.transaction(fn ->
                       Repo.query!("SET LOCAL lock_timeout = '1s'")
                       Communications.deliver_in_app(dispatch.id)
                     end)

                   result
                 end)
               end)
               |> Task.await()
             end)
  end

  @tag :connections
  test "two transactions replay a manual request and groups fire independently", %{f: f} do
    message = arm!(f, :holes_completed, %{milestone: 1, audience: :all_event_players})

    cleanup_after_test(message)
    parent = self()
    key = Ecto.UUID.generate()
    manual = arm!(f, :manual, %{audience: :specific_player, audience_id: hd(f.entries).player_id})
    cleanup_after_test(manual)

    tasks =
      for _ <- 1..2 do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
            send(parent, {:ready, pid})

            receive do
              :go -> Communications.trigger_manual_dispatch(f.admin, manual, key)
            after
              10_000 -> raise "start timeout"
            end
          end)
        end)
      end

    assert_receive {:ready, a}, 10_000
    assert_receive {:ready, b}, 10_000
    assert a != b
    Enum.each(tasks, &send(&1.pid, :go))

    assert [{:ok, %{id: id} = dispatch}, {:ok, %{id: id}}] =
             Enum.map(tasks, &Task.await(&1, 15_000))

    assert [%{state: :pending}] = deliveries(dispatch)

    handler = make_ref()

    :ok =
      :telemetry.attach(
        handler,
        [:golf_scoring, :repo, :query],
        &__MODULE__.capture_commit/4,
        self()
      )

    try do
      StandingsFixtures.submit(f, f.group, f.entries, f.start_hole, 0)
      assert_receive {:message_test, :receipt_written}
      assert_receive {:message_test, next}
      assert next == :deliveries_written
      assert_receive {:message_test, :committed}
    after
      :telemetry.detach(handler)
    end

    StandingsFixtures.submit(f, f.group_b, f.entries_b, f.start_hole, 0)

    assert length(identities(message)) == 2

    for {group, entries} <- [{f.group, f.entries}, {f.group_b, f.entries_b}] do
      dispatch =
        Repo.get_by!(MessageDispatch,
          event_message_id: message.id,
          trigger_identity: "holes_completed:#{group.id}:1"
        )

      assert Enum.sort(Enum.map(deliveries(dispatch), & &1.recipient_identity)) ==
               Enum.sort(Enum.map(entries, &"player:#{&1.player_id}"))
    end
  end

  def capture_commit(_, _, %{query: query}, owner) when owner == self() do
    cond do
      query =~ ~r/INSERT INTO .*"hole_submissions"/ ->
        send(owner, {:message_test, :receipt_written})

      query =~ ~r/INSERT INTO .*"message_deliveries"/ ->
        send(owner, {:message_test, :deliveries_written})

      query == "commit" ->
        send(owner, {:message_test, :committed})

      true ->
        :ok
    end
  end

  def capture_commit(_, _, _, _), do: :ok

  defp cleanup_after_test(message) do
    on_exit(fn ->
      {:ok, _} =
        Repo.transaction(fn ->
          ids = from(d in MessageDispatch, where: d.event_message_id == ^message.id, select: d.id)

          Repo.delete_all(
            from d in MessageDelivery, where: d.message_dispatch_id in subquery(ids)
          )

          Repo.delete_all(
            from a in GolfScoring.Audit.AuditEvent,
              where: a.target_type == "MessageDispatch" and a.target_id in subquery(ids)
          )

          Repo.delete_all(from d in MessageDispatch, where: d.event_message_id == ^message.id)
          Repo.delete_all(from m in Communications.EventMessage, where: m.id == ^message.id)
        end)
    end)
  end

  defp draft!(f, trigger, params) do
    attrs =
      Map.merge(
        %{
          round_id: f.round.id,
          trigger: trigger,
          body: "Clubhouse notice",
          audience: :playing_group,
          channels: [:in_app]
        },
        params
      )

    assert {:ok, draft} = Communications.create_event_message(f.admin, f.event.id, attrs)
    draft
  end

  defp arm!(f, trigger, params) do
    assert {:ok, message} = Communications.arm_event_message(f.admin, draft!(f, trigger, params))
    message
  end

  defp identities(message),
    do:
      Repo.all(
        from d in MessageDispatch,
          where: d.event_message_id == ^message.id,
          select: d.trigger_identity
      )

  defp deliveries(dispatch),
    do: Repo.all(from d in MessageDelivery, where: d.message_dispatch_id == ^dispatch.id)

  defp command(f, hole, index) do
    %{
      client_submission_id: Ecto.UUID.generate(),
      playing_group_id: f.group.id,
      round_hole_id: hole.id,
      expected_group_score_revision: index,
      captured_at: DateTime.utc_now(),
      results:
        Enum.map(f.entries, &%{round_entry_id: &1.id, outcome: :holed_out, gross_strokes: 4})
    }
  end
end
