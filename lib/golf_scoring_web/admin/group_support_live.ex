defmodule GolfScoringWeb.Admin.GroupSupportLive do
  use GolfScoringWeb, :live_view
  alias GolfScoring.Accounts.Checks.ActiveEventRole
  alias GolfScoring.Competition
  alias GolfScoring.Competition.Services.HandoverGroupRole
  alias GolfScoring.Scoring.Services.GroupSupport

  @impl true
  def mount(%{"event_id" => event, "round_id" => round} = params, _, socket) do
    {:ok,
     socket
     |> assign(
       staff: socket.assigns.current_staffuser,
       event: event,
       round: round,
       group: if(socket.assigns.live_action == :show, do: params["group_id"]),
       notice: nil,
       index: ~p"/admin/events/#{event}/rounds/#{round}/group-support"
     )
     |> refresh()}
  end

  defp refresh(socket) do
    a = socket.assigns
    data = GroupSupport.load(a.staff, a.event, a.round, a.group)

    manager =
      is_map(data) and
        ActiveEventRole.authorized?(a.staff.id, a.event, [:event_admin, :competition_manager])

    assign(socket,
      data: data,
      can_assign: manager and data.round_state in [:draft, :ready],
      withdrawal: withdrawal_scope(manager, data),
      observation: nil
    )
  end

  defp withdrawal_scope(true, %{
         round_state: :scoring_open,
         state: state,
         revision: n,
         receipt: %{revision: n, next_id: hole, next_number: number},
         members: members
       })
       when state in [:playing, :attention_required] and n in 1..17 and not is_nil(hole) do
    players =
      for m <- members,
          m.participation_status == :active,
          m.registration_status in [:expected, :checked_in],
          do: {m.name, m.id}

    if players != [], do: %{players: players, hole: hole, number: number}
  end

  defp withdrawal_scope(_, _), do: nil

  @impl true
  def handle_event(
        "prepare_withdrawal",
        %{
          "hole_id" => hole,
          "entry_id" => entry,
          "reason" => reason,
          "location" => location
        },
        %{assigns: %{withdrawal: %{hole: hole} = scope, observation: nil}} = socket
      )
      when is_binary(reason) and is_binary(location) do
    with {name, ^entry} <- List.keyfind(scope.players, entry, 1),
         true <- String.trim(reason) != "",
         true <- String.trim(location) != "" do
      observation = %{
        id: Ecto.UUID.generate(),
        entry: entry,
        name: name,
        reason: reason,
        location: location,
        observed_at: nil
      }

      {:noreply, assign(socket, observation: observation, notice: nil)}
    else
      _ ->
        {:noreply,
         assign(socket, :notice, "Choose a player and enter the reason and observation location.")}
    end
  end

  def handle_event(
        "witness_withdrawal",
        %{"id" => id},
        %{assigns: %{observation: %{id: id, observed_at: nil} = observation}} = socket
      ) do
    witnessed = %{observation | observed_at: DateTime.utc_now(:microsecond)}
    {:noreply, assign(socket, :observation, witnessed)}
  end

  def handle_event(
        "confirm_withdrawal",
        %{"observation_id" => id},
        %{assigns: %{observation: %{id: id, observed_at: %DateTime{}} = observation} = a} = socket
      ) do
    attrs = %{
      reason: observation.reason,
      attestation: %{
        observed_at: observation.observed_at,
        method: "direct_visual",
        observation_location: observation.location,
        round_id: a.round,
        playing_group_id: a.group,
        effective_round_hole_id: a.withdrawal.hole,
        effective_play_index: a.data.revision,
        confirms_unplayed?: true
      }
    }

    notice =
      case Competition.accept_round_entry_withdrawal(
             a.staff,
             a.event,
             a.round,
             a.group,
             observation.entry,
             attrs
           ) do
        {:ok, _} ->
          "Withdrawal recorded for #{observation.name} from hole #{a.withdrawal.number}."

        {:error, _} ->
          "Withdrawal not recorded. Review your access and check the next tee again."
      end

    {:noreply, socket |> assign(:notice, notice) |> refresh()}
  end

  def handle_event(
        "assign_role",
        %{"role" => role, "entry_id" => entry},
        %{assigns: %{can_assign: true} = a} = socket
      )
      when role in ["primary_scorer", "designated_verifier"] do
    notice =
      with true <- List.keymember?(a.data.options, entry, 1),
           {:ok, _} <- assign_role(role, a, entry) do
        "Role assigned."
      else
        _ -> "No change made. Check the current roles and available players."
      end

    {:noreply, socket |> assign(:notice, notice) |> refresh()}
  end

  def handle_event(
        "fill_vacancy",
        %{"vacancy_id" => id, "entry_id" => entry},
        %{assigns: %{data: %{vacancies: vacancies}} = a} = socket
      ) do
    notice =
      with {role, ^id} <- Enum.find(vacancies, fn {_, vacancy_id} -> vacancy_id == id end),
           true <- List.keymember?(a.data.vacancy_options, entry, 1),
           {:ok, result} <-
             Competition.fill_group_role_vacancy(
               a.staff,
               a.event,
               a.round,
               a.group,
               entry,
               role,
               id
             ) do
        if result.attention_cleared?,
          do: "Vacancy filled. Scoring can resume.",
          else: "Vacancy filled. The group still needs attention."
      else
        _ -> "No change made. Check the current roles and available players."
      end

    {:noreply, socket |> assign(:notice, notice) |> refresh()}
  end

  def handle_event(
        "handover",
        %{"assignment" => id, "replacement" => replacement},
        %{assigns: %{data: %{members: members}} = a} = socket
      )
      when is_binary(id) do
    result =
      with %{role: role} <- Enum.find(members, &(&1.assignment == id)),
           true <- Enum.any?(a.data.options, fn {_, value} -> value == replacement end) do
        HandoverGroupRole.run(a.staff, a.event, a.round, a.group, replacement, role, id)
      else
        _ -> {:error, :invalid_selection}
      end

    notice =
      case result do
        {:ok, _} ->
          "Role handed over. The previous assignment is no longer valid."

        {:error, :stale_assignment} ->
          "The role changed. Review the current holder before trying again."

        _ ->
          "No change made. Check the round and the replacement player."
      end

    {:noreply, socket |> assign(:notice, notice) |> refresh()}
  end

  def handle_event(_, _, socket), do: {:noreply, socket |> assign(:notice, nil) |> refresh()}

  defp assign_role("primary_scorer", a, entry),
    do: Competition.assign_primary_scorer(a.staff, a.event, a.round, a.group, entry)

  defp assign_role("designated_verifier", a, entry),
    do: Competition.assign_designated_verifier(a.staff, a.event, a.round, a.group, entry)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        current_staff_user={@staff}
        event_id={@event}
        round_id={@round}
        current_path={@index}
        page_title="Group support"
      >
        <div
          id="group-support"
          class="max-w-3xl space-y-5 [overflow-wrap:anywhere] [&_.label]:text-base-content"
        >
          <p :if={!@data} role="alert">Group support is unavailable.</p>
          <ul :if={is_list(@data)} class="divide-y divide-base-300">
            <li :if={@data == []}>No groups available.</li>
            <li :for={g <- @data}>
              <.link
                navigate={~p"/admin/events/#{@event}/rounds/#{@round}/groups/#{g.id}/support"}
                class="block py-4 underline underline-offset-4 focus-visible:outline-2"
              >
                {g.start} · Group {String.slice(g.id, 0, 8)}
                <span class="block text-sm">{Phoenix.Naming.humanize(g.state)}</span>
              </.link>
            </li>
          </ul>
          <div :if={is_map(@data)} class="space-y-5">
            <.link
              navigate={@index}
              class="inline-block underline underline-offset-4 focus-visible:outline-2"
            >All groups</.link>
            <section class="space-y-2">
              <h2 id="group-start" class="text-xl font-semibold">
                {@data.start} · Group {String.slice(@data.id, 0, 8)}
              </h2>
              <p>
                {Phoenix.Naming.humanize(@data.state)} · {Phoenix.Naming.humanize(@data.round_state)}
              </p>
              <p id="last-receipt">
                Last accepted:
                <%= if @data.receipt do %>
                  Hole {@data.receipt.hole} · revision {@data.receipt.revision}
                <% else %>
                  No holes submitted
                <% end %>
              </p>
              <p>Group revision {@data.revision}</p>
              <p id="blockers">
                Awaiting verification: {@data.pending} · Unresolved queries: {@data.queries}
              </p>
              <button phx-click="refresh" class={control()}>Refresh status</button>
            </section>
            <p :if={Enum.any?(@data.members, & &1.role)}>
              Handing over a role invalidates queued work from the old assignment. Check for unsent scores on the previous device first.
            </p>
            <p :if={@notice} role="status">{@notice}</p>
            <section
              :for={role <- [:primary_scorer, :designated_verifier]}
              id={role}
              class="space-y-3 border-t border-base-300 pt-5"
            >
              <h2 class="font-semibold">{Phoenix.Naming.humanize(role)}</h2>
              <%= if holder = Enum.find(@data.members, &(&1.role == role)) do %>
                <p>{holder.name} · Version {holder.version}</p>
                <form
                  :if={@data.options != []}
                  phx-submit="handover"
                  id={"handover-#{holder.assignment}"}
                  class="max-w-md space-y-3"
                >
                  <input type="hidden" name="assignment" value={holder.assignment} />
                  <.input
                    type="select"
                    label={"New #{Phoenix.Naming.humanize(role) |> String.downcase()}"}
                    name="replacement"
                    id={"replace-#{role}"}
                    value=""
                    prompt="Choose a player"
                    options={@data.options}
                    required
                    class={field_class()}
                  />
                  <button class={control()}>Hand over {Phoenix.Naming.humanize(role)
                  |> String.downcase()}</button>
                </form>
                <p :if={@data.options == []}>No eligible replacement available.</p>
              <% else %>
                <% vacancy = Map.has_key?(@data.vacancies, role) %>
                <% options = if vacancy, do: @data.vacancy_options, else: @data.options %>
                <p>{if vacancy, do: "Vacant after withdrawal", else: "Unassigned"}</p>
                <.form
                  :if={(@can_assign or vacancy) and options != []}
                  id={if vacancy, do: "fill-#{role}", else: "assign-#{role}"}
                  for={%{}}
                  phx-submit={if vacancy, do: "fill_vacancy", else: "assign_role"}
                  class="max-w-md space-y-3"
                >
                  <input :if={vacancy} type="hidden" name="vacancy_id" value={@data.vacancies[role]} />
                  <input :if={!vacancy} type="hidden" name="role" value={role} />
                  <.input
                    type="select"
                    label={"Choose a #{Phoenix.Naming.humanize(role) |> String.downcase()}"}
                    name="entry_id"
                    id={if vacancy, do: "vacancy-#{role}", else: "initial-#{role}"}
                    value=""
                    prompt="Choose a player"
                    options={options}
                    required
                    class={field_class()}
                  />
                  <button class={control()} phx-disable-with="Assigning…">
                    {if vacancy, do: "Replace", else: "Assign"} {if role == :primary_scorer,
                      do: "scorer",
                      else: "verifier"}
                  </button>
                </.form>
                <p :if={vacancy and options == []}>No eligible replacement available.</p>
                <p :if={@can_assign and @data.options == []}>
                  Add another eligible player to this group.
                </p>
              <% end %>
            </section>
            <section
              :if={@withdrawal}
              id="withdrawal"
              class="max-w-md space-y-3 border-t border-base-300 pt-5"
            >
              <h2 class="font-semibold">Withdraw a player during play</h2>
              <.form
                :if={!@observation}
                for={%{}}
                id="observe-withdrawal"
                phx-submit="prepare_withdrawal"
                class="space-y-3"
              >
                <input type="hidden" name="hole_id" value={@withdrawal.hole} />
                <.input
                  type="select"
                  label="Player withdrawing"
                  name="entry_id"
                  id="withdraw-player"
                  value=""
                  prompt="Choose a player"
                  options={@withdrawal.players}
                  required
                  class={field_class()}
                />
                <.input
                  label="Reason for withdrawal"
                  name="reason"
                  id="withdraw-reason"
                  value=""
                  required
                  class={field_class()}
                />
                <.input
                  label="Where are you observing from?"
                  name="location"
                  id="withdraw-location"
                  value=""
                  required
                  class={field_class()}
                />
                <p>
                  Check the group in person at the tee for hole {@withdrawal.number}. Only proceed if nobody has started that hole.
                </p>
                <button class={control()} phx-disable-with="Checking…">Review withdrawal</button>
              </.form>
              <div :if={@observation} class="space-y-3">
                <p>
                  Withdraw <strong>{@observation.name}</strong> from hole {@withdrawal.number} onward?
                </p>
                <p><strong>Reason</strong> {@observation.reason}</p>
                <p>Observed from {@observation.location}</p>
                <div :if={!@observation.observed_at} class="space-y-3">
                  <p>
                    Look at the group at the tee for hole {@withdrawal.number} now. Your check is valid for 60 seconds.
                  </p>
                  <button
                    type="button"
                    id="witness-withdrawal"
                    phx-click="witness_withdrawal"
                    phx-value-id={@observation.id}
                    class={control()}
                  >I see nobody has started</button>
                  <button type="button" class={control()} phx-click="refresh">Cancel</button>
                </div>
                <.form
                  :if={@observation.observed_at}
                  for={%{}}
                  id="confirm-withdrawal"
                  phx-submit="confirm_withdrawal"
                  class="space-y-3"
                >
                  <input type="hidden" name="observation_id" value={@observation.id} />
                  <p>
                    Confirm within 60 seconds of your check. Cancel if play has started. This withdrawal is permanent.
                  </p>
                  <button class={control()} phx-disable-with="Saving…">Confirm withdrawal</button>
                  <button type="button" class={control()} phx-click="refresh">Cancel</button>
                </.form>
              </div>
            </section>
          </div>
        </div>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp field_class,
    do:
      "block w-full min-h-11 rounded border border-current bg-base-100 px-3 focus-visible:outline-2"

  defp control,
    do:
      "min-h-11 cursor-pointer rounded border border-current px-4 py-2 font-semibold hover:bg-base-200 focus-visible:outline-2"
end
