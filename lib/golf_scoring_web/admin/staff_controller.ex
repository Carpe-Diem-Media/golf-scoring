defmodule GolfScoringWeb.Admin.StaffController do
  use GolfScoringWeb, :controller
  alias GolfScoring.Accounts.Services.ProvisionStaffUser

  def create(conn, %{"staff" => staff}) when is_map(staff) do
    attrs = %{
      email: staff["email"],
      password: staff["password"],
      password_confirmation: staff["password_confirmation"]
    }

    case ProvisionStaffUser.provision(conn.assigns.current_staff_user, attrs) do
      {:ok, _} ->
        put_flash(conn, :info, "Staff account created.")

      {:error, :email_already_exists} ->
        put_flash(conn, :error, "A staff account already uses this email.")

      {:error, :invalid_credentials} ->
        put_flash(
          conn,
          :error,
          "Check the email and matching passwords of at least 15 characters."
        )

      {:error, _} ->
        put_flash(conn, :error, "Staff account could not be created.")
    end
    |> redirect(to: ~p"/admin/staff")
  end

  def create(conn, _params), do: send_resp(conn, :bad_request, "Invalid staff details.")
end
