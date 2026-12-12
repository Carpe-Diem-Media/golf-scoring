defmodule GolfScoring.TestDatabase do
  @moduledoc false

  @mix_env Mix.env()

  def verify_identity!(mix_env \\ @mix_env) do
    env = Map.new(~w(MIX_ENV CI GITHUB_ACTIONS GITHUB_REPOSITORY), &{&1, System.get_env(&1)})
    rows = GolfScoring.Repo.query!("SELECT current_database(), current_user").rows
    validate!(mix_env, env, rows)
  end

  def validate!(
        :test,
        %{
          "MIX_ENV" => "test",
          "CI" => nil,
          "GITHUB_ACTIONS" => nil,
          "GITHUB_REPOSITORY" => nil
        },
        [["golf_scoring_test", "golf_scoring_test"]]
      ),
      do: :ok

  def validate!(
        :test,
        %{
          "MIX_ENV" => "test",
          "CI" => "true",
          "GITHUB_ACTIONS" => "true",
          "GITHUB_REPOSITORY" => "Carpe-Diem-Media/golf-scoring"
        },
        [["golf_scoring_test", "golf_scoring_ci"]]
      ),
      do: :ok

  def validate!(_, _, _), do: raise("refusing tests outside the allocated test environment")
end
