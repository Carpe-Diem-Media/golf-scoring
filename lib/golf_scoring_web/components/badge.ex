defmodule GolfScoringWeb.Components.Badge do
  @moduledoc """
  Mishka Chelekom 0.0.10 badge, adapted to the small, non-dismissible
  status variant and the application's colour tokens.
  """

  use Phoenix.Component

  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def badge(assigns) do
    ~H"""
    <span
      id={@id}
      role="status"
      class={[
        "inline-flex items-center justify-center rounded-md px-2.5 py-0.5 text-[13px] font-medium leading-5",
        "bg-fairway-soft text-fairway",
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end
end
