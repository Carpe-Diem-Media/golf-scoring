defmodule GolfScoring.TestDatabaseTest do
  use ExUnit.Case, async: true

  alias GolfScoring.TestDatabase

  @local %{"MIX_ENV" => "test", "CI" => nil, "GITHUB_ACTIONS" => nil, "GITHUB_REPOSITORY" => nil}
  @ci %{
    "MIX_ENV" => "test",
    "CI" => "true",
    "GITHUB_ACTIONS" => "true",
    "GITHUB_REPOSITORY" => "Carpe-Diem-Media/golf-scoring"
  }
  @local_rows [["golf_scoring_test", "golf_scoring_test"]]
  @ci_rows [["golf_scoring_test", "golf_scoring_ci"]]

  test "only the allocated database and runner-specific role are accepted" do
    assert :ok = TestDatabase.validate!(:test, @local, @local_rows)
    assert :ok = TestDatabase.validate!(:test, @ci, @ci_rows)

    for {mix, env, rows} <- [
          {:dev, @local, @local_rows},
          {:test, %{@local | "MIX_ENV" => nil}, @local_rows},
          {:test, @local, [["golf_scoring_dev", "golf_scoring_test"]]},
          {:test, @local, [["golf_scoring_test", "golf_scoring_dev"]]},
          {:test, @local, @ci_rows},
          {:test, @ci, @local_rows},
          {:test, %{@ci | "GITHUB_REPOSITORY" => "other/repo"}, @ci_rows}
        ] do
      assert_raise RuntimeError, "refusing tests outside the allocated test environment", fn ->
        TestDatabase.validate!(mix, env, rows)
      end
    end
  end

  test "local test entry point has no automatic database setup" do
    refute Keyword.has_key?(Mix.Project.config()[:aliases], :test)
  end
end
