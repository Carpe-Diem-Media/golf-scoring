defmodule GolfScoringWeb.Admin.SignInOverrides do
  @moduledoc false
  use AshAuthentication.Phoenix.Overrides

  override AshAuthentication.Phoenix.SignInLive do
    set(:root_class, "grid min-h-dvh place-items-center bg-clubhouse px-4 py-10")
  end

  override AshAuthentication.Phoenix.Components.SignIn do
    set(:root_class, "course-panel w-full max-w-md border-t-4 border-t-fairway")
  end

  override AshAuthentication.Phoenix.Components.Banner do
    set(:href_url, nil)
    set(:image_url, nil)
    set(:dark_image_url, nil)
    set(:root_class, "border-b border-line pb-4")
    set(:text, "Golf Live Scoring · Staff")
    set(:text_class, "font-semibold text-fairway")
  end

  override AshAuthentication.Phoenix.Components.Password.SignInForm do
    set(:label_class, "mb-5 text-2xl font-semibold tracking-tight")
  end

  override AshAuthentication.Phoenix.Components.Password.Input do
    set(:field_class, "mb-4")
    set(:label_class, "mb-1 block text-sm font-medium")
    set(:input_class, "course-control")
    set(:input_class_with_error, "course-control border-red-700")
    set(:submit_class, "course-action mt-2 w-full")

    # A delayed email validation can clear the password during an immediate Enter submission.
    set(:input_debounce, "blur")
  end
end
