defmodule GolfScoringWeb.Admin.SignInOverrides do
  @moduledoc false
  use AshAuthentication.Phoenix.Overrides

  override AshAuthentication.Phoenix.Components.Password.Input do
    # A delayed email validation can clear the password during an immediate Enter submission.
    set(:input_debounce, "blur")
  end
end
