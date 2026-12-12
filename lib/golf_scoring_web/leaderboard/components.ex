defmodule GolfScoringWeb.Leaderboard.Components do
  @moduledoc false
  use GolfScoringWeb, :html

  attr :id, :string, required: true
  attr :caption, :string, required: true
  attr :rows, :list, required: true

  def standings(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table
        id={@id}
        class="w-full text-left text-sm max-sm:block sm:[&_td]:pr-3 sm:[&_th]:pr-3"
      >
        <caption class="sr-only">{@caption}</caption>
        <thead class="max-sm:sr-only">
          <tr class="border-b border-base-300">
            <th scope="col">Position</th><th scope="col">Side</th><th scope="col">Subtotal</th><th scope="col">
              Holes completed
            </th><th scope="col">Status</th>
          </tr>
        </thead>
        <tbody class="max-sm:block">
          <tr
            :for={row <- @rows}
            class="border-b border-base-300 max-sm:grid max-sm:grid-cols-2 max-sm:gap-3 max-sm:py-4"
          >
            <td class="sm:py-3">
              <span aria-hidden="true" class="block font-semibold sm:hidden">Position</span>
              {row.position || "Unranked"}
            </td>
            <th scope="row" class="break-all font-normal max-sm:order-first max-sm:col-span-2">
              <span aria-hidden="true" class="block font-semibold sm:hidden">Side</span>
              {row.side_id}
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
