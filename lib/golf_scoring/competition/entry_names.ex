defmodule GolfScoring.Competition.EntryNames do
  @moduledoc "Distinguishes same-name players in staff lists without exposing contact details."

  def label(name, nil), do: name
  def label(name, entry_id), do: "#{name} (#{String.slice(entry_id, 0, 8)})"

  def distinguish(entries) do
    counts = Enum.frequencies_by(entries, & &1.name)

    Enum.map(entries, fn entry ->
      if counts[entry.name] > 1 do
        %{entry | name: label(entry.name, entry.id)}
      else
        entry
      end
    end)
  end
end
