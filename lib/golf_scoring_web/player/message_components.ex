defmodule GolfScoringWeb.Player.MessageComponents do
  @moduledoc false
  use GolfScoringWeb, :html

  attr :messages, :list, required: true
  attr :error, :boolean, required: true

  def inbox(assigns) do
    ~H"""
    <section id="player-messages" aria-labelledby="messages-heading">
      <div class="flex flex-wrap items-center justify-between gap-2 border-b border-line">
        <h2 id="messages-heading" class="text-lg font-semibold">Event messages</h2>
        <button
          type="button"
          phx-click="refresh_messages"
          class="course-secondary"
          phx-disable-with="Working…"
        >Refresh</button>
      </div>
      <p :if={is_nil(@messages)} role="alert" class="pt-3 text-sm">
        Messages are unavailable. Try refreshing.
      </p>
      <p :if={@messages == []} role="status" class="pt-3 text-sm">No event messages yet.</p>
      <p :if={@error} role="alert" class="pt-3 text-sm">
        We couldn't update that message. Check the latest list below.
      </p>
      <ul :if={@messages} class="divide-y divide-line">
        <li :for={message <- @messages} id={"notice-#{message.id}"} class="space-y-3 py-4">
          <p class="whitespace-pre-wrap [overflow-wrap:anywhere]">{message.body}</p>
          <div class="flex flex-wrap items-center justify-between gap-2">
            <p class="text-sm font-semibold text-fairway" role="status">{status(message)}</p>
            <button
              :if={
                message.read_state == :unseen or
                  (message.read_state == :seen and message.acknowledgement != :none)
              }
              type="button"
              phx-click={if message.read_state == :unseen, do: "mark_seen", else: "acknowledge"}
              phx-value-id={message.id}
              class="course-secondary"
              phx-disable-with="Working…"
            >{if message.read_state == :unseen, do: "Mark as read", else: "Acknowledge"}</button>
          </div>
        </li>
      </ul>
    </section>
    """
  end

  defp status(%{read_state: :acknowledged}), do: "Acknowledged"

  defp status(%{read_state: :unseen, acknowledgement: :required}),
    do: "Unread. Acknowledgement required."

  defp status(%{read_state: :unseen}), do: "Unread"
  defp status(%{acknowledgement: :required}), do: "Acknowledgement required"
  defp status(%{acknowledgement: :optional}), do: "Acknowledgement optional"
  defp status(_), do: "Read"
end
