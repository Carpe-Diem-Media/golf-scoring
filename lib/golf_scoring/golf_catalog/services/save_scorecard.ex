defmodule GolfScoring.GolfCatalog.Services.SaveScorecard do
  @moduledoc "Saves an organiser's marker and its rating profile together."

  alias GolfScoring.GolfCatalog
  alias GolfScoring.GolfCatalog.TeeRatingProfile
  alias GolfScoring.Repo

  def run(event_id, course_id, marker, attrs, editing_id, staff) do
    Repo.transaction(fn ->
      # The marker upsert serializes saves to this marker before the profile identity check.
      with {:ok, tee} <-
             GolfCatalog.configure_tee_set(event_id, %{course_id: course_id, name: marker},
               actor: staff
             ),
           :ok <- check_target(tee.id, attrs.rating_label, editing_id),
           {:ok, profile} <-
             GolfCatalog.configure_tee_rating_profile(
               event_id,
               Map.put(attrs, :tee_set_id, tee.id),
               actor: staff
             ) do
        profile
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp check_target(tee_id, label, editing_id) do
    case Repo.get_by(TeeRatingProfile, tee_set_id: tee_id, rating_label: label) do
      nil -> :ok
      %{id: ^editing_id} -> :ok
      _ -> {:error, :profile_exists}
    end
  end
end
