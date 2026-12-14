defmodule GolfScoring.GolfCatalog.Services.SaveScorecard do
  @moduledoc "Saves an organiser's marker and its rating profile together."

  alias GolfScoring.GolfCatalog
  alias GolfScoring.GolfCatalog.TeeRatingProfile
  alias GolfScoring.Repo

  def run(event_id, course_id, marker, attrs, original, staff) do
    Repo.transaction(fn ->
      # The marker upsert serializes saves to this marker before the profile identity check.
      with {:ok, tee} <-
             GolfCatalog.configure_tee_set(event_id, %{course_id: course_id, name: marker},
               actor: staff
             ),
           :ok <- check_target(tee.id, attrs.rating_label, original),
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

  @scoring_fields [:course_rating, :slope_rating, :total_par, :hole_ratings]

  defp check_target(tee_id, label, original) do
    case Repo.get_by(TeeRatingProfile, tee_set_id: tee_id, rating_label: label) do
      nil ->
        :ok

      %{id: id} = current when id == original.id ->
        if Map.take(current, @scoring_fields) == Map.take(original, @scoring_fields),
          do: :ok,
          else: {:error, :stale_profile}

      _ ->
        {:error, :profile_exists}
    end
  end
end
