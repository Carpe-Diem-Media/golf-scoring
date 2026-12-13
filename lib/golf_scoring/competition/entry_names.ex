defmodule GolfScoring.Competition.EntryNames do
  @moduledoc "Distinguishes same-name players in staff lists without exposing contact details."

  def distinguish(entries) do
    counts = Enum.frequencies_by(entries, & &1.name)

    Enum.map(entries, fn entry ->
      if counts[entry.name] > 1 do
        %{entry | name: "#{entry.name} (#{String.slice(entry.id, 0, 8)})"}
      else
        entry
      end
    end)
  end
end
