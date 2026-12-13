defmodule GolfScoringWeb.Admin.RegistrationLive do
  use GolfScoringWeb, :live_view
  alias GolfScoring.Accounts
  alias GolfScoring.Competition
  alias GolfScoring.Competition.Registration

  @impl true
  def mount(%{"event_id" => event, "round_id" => round}, _, socket) do
    {:ok,
     socket
     |> assign(
       event: event,
       round: round,
       staff: socket.assigns.current_staffuser,
       notice: nil,
       search: "",
       path: ~p"/admin/events/#{event}/rounds/#{round}/registration"
     )
     |> reload()}
  end

  defp reload(socket) do
    a = socket.assigns
    assign(socket, :data, Registration.load(a.staff, a.event, a.round))
  end

  @impl true
  def handle_event("search", %{"search" => text}, socket) when is_binary(text),
    do: {:noreply, socket |> assign(search: text, notice: nil) |> reload()}

  def handle_event(action, params, socket) do
    result = perform(socket.assigns, action, params)

    notice =
      case result do
        {:ok, _} ->
          "Registration updated."

        {:error, _} when action == "add" ->
          "Check the name and make sure this player is not already entered."

        _ ->
          "No change made. Check your permissions, the round status and any active group roles."
      end

    {:noreply, socket |> assign(notice: notice) |> reload()}
  end

  defp perform(a, "add", %{"player" => params}),
    do: Registration.add(a.staff, a.event, a.round, params)

  defp perform(%{data: %{rows: rows}} = a, action, %{"id" => id}) do
    case Enum.find(rows, &(&1.entry.id == id)) do
      nil ->
        {:error, :unavailable}

      %{entry: e, grant: grant} when action == "revoke" and not is_nil(grant) ->
        Accounts.revoke_player_access(a.staff, e.event_id, e.player_id, grant)

      %{entry: e} ->
        change(action, e, a.staff)
    end
  end

  defp perform(_, _, _), do: {:error, :unavailable}

  defp change("check_in", e, actor), do: Competition.check_in_round_entry(e, actor: actor)
  defp change("no_show", e, actor), do: Competition.mark_no_show(e, actor: actor)
  defp change("withdraw", e, actor), do: Competition.withdraw_before_start(e, actor: actor)
  defp change(_, _, _), do: {:error, :unavailable}

  defp filter(rows, search),
    do:
      Enum.filter(
        rows,
        &String.contains?(String.downcase(&1.name), String.downcase(String.trim(search)))
      )

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{staff: @staff}}>
      <AppShell.staff
        flash={@flash}
        current_staff_user={@staff}
        event_id={@event}
        round_id={@round}
        current_path={@path}
        page_title="Registration"
      >
        <p :if={!@data} role="alert">Registration is unavailable.</p>
        <section
          :if={@data}
          id="registration"
          class="max-w-3xl space-y-5 [overflow-wrap:anywhere] [&_.label]:text-base-content"
        >
          <p :if={@notice} role="status">{@notice}</p>
          <p :if={!@data.portal_available?}>
            Player links are unavailable. Publish the event with a name, playing date and at least one non-cancelled round.
          </p>
          <details :if={@data.add}>
            <summary class="cursor-pointer py-3 font-semibold focus-visible:outline-2">
              Add a player
            </summary>
            <form
              :if={@data.players != []}
              id="add-existing"
              phx-submit="add"
              class="max-w-md space-y-3 pb-5"
            >
              <.input
                name="player[player_id]"
                id="event-player"
                type="select"
                label="Existing event player"
                value=""
                prompt="Choose a player"
                options={@data.players}
                required
                class={field()}
              />
              <button class={control()}>Add to round</button>
            </form>
            <form id="add-player" phx-submit="add" class="max-w-md space-y-3">
              <p>Create a new player only if they are new to this event.</p>
              <.input
                name="player[first_name]"
                id="first-name"
                label="First name"
                value=""
                required
                class={field()}
              />
              <.input
                name="player[surname]"
                id="surname"
                label="Surname"
                value=""
                required
                class={field()}
              />
              <button class={control()} phx-disable-with="Adding…">Enter new player</button>
            </form>
          </details>
          <form phx-change="search" phx-submit="search" id="find-player" class="max-w-md">
            <.input
              id="search-player"
              name="search"
              type="search"
              label="Find a player"
              value={@search}
              phx-debounce="250"
              class={field()}
            />
          </form>
          <% rows = filter(@data.rows, @search) %>
          <p :if={rows == []}>No matching players.</p>
          <article
            :for={row <- rows}
            id={"entry-#{row.entry.id}"}
            class="space-y-3 border-t border-base-300 pt-5"
          >
            <h2 class="text-lg font-semibold">{row.name}</h2>
            <p>
              {Phoenix.Naming.humanize(row.entry.registration_status)} · {row.start ||
                "Start unassigned"}
            </p>
            <p>
              {if row.tee, do: "#{row.tee} (#{row.rating})", else: "Tee unassigned"} · {if row.confirmed,
                do: "Handicap confirmed",
                else: "Handicap pending"}
            </p>
            <div
              :if={
                @data.desk and row.entry.registration_status in [:expected, :checked_in] and
                  row.entry.participation_status == :not_started
              }
              class="flex flex-wrap gap-3"
            >
              <button
                :if={row.entry.registration_status == :expected}
                phx-click="check_in"
                phx-value-id={row.entry.id}
                class={control()}
              >Check in</button>
              <button
                phx-click="no_show"
                phx-value-id={row.entry.id}
                data-confirm="Mark this player as a no-show?"
                class={control()}
              >Mark no-show</button>
              <button
                phx-click="withdraw"
                phx-value-id={row.entry.id}
                data-confirm="Withdraw this player before play?"
                class={control()}
              >Withdraw</button>
            </div>
            <div class="flex flex-wrap items-center gap-3">
              <.form
                :if={@data.portal_available? and (row.grant || @data.desk)}
                for={%{}}
                method="post"
                action={~p"/admin/events/#{@event}/rounds/#{@round}/registration/access"}
                id={"access-#{row.entry.id}"}
              >
                <input type="hidden" name="entry" value={row.entry.id} />
                <input type="hidden" name="grant" value={Registration.grant_version(row.grant)} />
                <button
                  class={control()}
                  data-confirm={if row.grant, do: "Replace this player's link for the entire event?"}
                >{if row.grant, do: "Reissue access link", else: "Issue access link"}</button>
              </.form>
              <button
                :if={@data.manager && row.grant}
                phx-click="revoke"
                phx-value-id={row.entry.id}
                class={control()}
                data-confirm="Revoke this player's access to the entire event?"
              >Revoke access</button>
            </div>
          </article>
        </section>
      </AppShell.staff>
    </Layouts.app>
    """
  end

  defp field,
    do:
      "block w-full min-h-11 rounded border border-current bg-base-100 px-3 focus-visible:outline-2"

  defp control,
    do:
      "min-h-11 cursor-pointer rounded border border-current px-4 py-2 font-semibold hover:bg-base-200 focus-visible:outline-2"
end
