defmodule GolfScoringWeb.Leaderboard.Components do
  @moduledoc false
  use GolfScoringWeb, :html

  attr :id, :string, required: true
  attr :caption, :string, required: true
  attr :side_labels, :map, required: true
  attr :rows, :list, required: true

  def standings(assigns) do
    ~H"""
    <div class="course-panel overflow-x-auto tabular-nums">
      <table
        id={@id}
        class="w-full text-left text-sm max-sm:block sm:[&_td]:pr-3 sm:[&_th]:pr-3"
      >
        <caption class="sr-only">{@caption}</caption>
        <thead class="text-fairway max-sm:sr-only sm:[&_th]:pb-3">
          <tr class="border-b border-line">
            <th scope="col">Position</th><th scope="col">Side</th><th scope="col">Subtotal</th><th scope="col">
              Holes completed
            </th><th scope="col">Status</th>
          </tr>
        </thead>
        <tbody class="max-sm:block">
          <tr
            :for={row <- @rows}
            data-side-id={row.side_id}
            class="border-b border-line max-sm:grid max-sm:grid-cols-2 max-sm:gap-3 max-sm:py-4"
          >
            <td class="font-semibold sm:py-4">
              <span aria-hidden="true" class="block font-semibold sm:hidden">Position</span>
              {row.position || "Unranked"}
            </td>
            <th scope="row" class="wrap-anywhere font-semibold max-sm:order-first max-sm:col-span-2">
              <span aria-hidden="true" class="block font-semibold sm:hidden">Side</span>
              {@side_labels[row.side_id] || "Side #{String.slice(row.side_id, 0, 8)}"}
            </th>
            <td>
              <span aria-hidden="true" class="block font-semibold sm:hidden">Subtotal</span>
              {row.subtotal}
            </td>
            <td>
              <span aria-hidden="true" class="block font-semibold sm:hidden">Holes completed</span>
              {row.holes_completed}
            </td>
            <td>
              <span aria-hidden="true" class="block font-semibold sm:hidden">Status</span>
              {status(row.display_status)}
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  def publication(%{official?: true}), do: "Official"
  def publication(%{official?: false}), do: "Provisional"
  def publication(nil), do: nil

  defp status(:official), do: "Official"
  defp status(:under_review), do: "Under review"
  defp status(:unranked), do: "Unranked"
  defp status(:provisional), do: "Provisional"
end
