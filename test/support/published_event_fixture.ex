defmodule GolfScoring.PublishedEventFixture do
  @moduledoc false

  def publish!(event) do
    event
    |> Ecto.Changeset.change(state: :published, name: "Summer Cup", playing_date: ~D[2027-01-16])
    |> GolfScoring.Repo.update!()
  end
end
