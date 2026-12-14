defmodule GolfScoring.GolfCatalog.Services.CreateStandardCourse do
  @moduledoc "Creates an organiser's course with 18 physical holes in one transaction."

  alias GolfScoring.GolfCatalog
  alias GolfScoring.Repo

  def run(event_id, params, staff) do
    Repo.transaction(fn ->
      case GolfCatalog.create_course(event_id, params, actor: staff) do
        {:ok, course} ->
          Enum.each(1..18, &create_hole!(event_id, course.id, &1, staff))
          course

        {:error, error} ->
          Repo.rollback(error)
      end
    end)
  end

  defp create_hole!(event_id, course_id, hole_number, staff) do
    case GolfCatalog.configure_course_hole(
           event_id,
           %{course_id: course_id, hole_number: hole_number},
           actor: staff
         ) do
      {:ok, _} -> :ok
      {:error, error} -> Repo.rollback(error)
    end
  end
end
