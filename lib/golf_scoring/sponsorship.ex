defmodule GolfScoring.Sponsorship do
  @moduledoc "Event-owned sponsor content and placements, independent of scoring."
  use Ash.Domain

  resources do
    resource GolfScoring.Sponsorship.Sponsor
    resource GolfScoring.Sponsorship.SponsorPlacement
  end

  alias GolfScoring.Sponsorship.Management

  defdelegate management_view(actor, event_id), to: Management
  defdelegate create_sponsor(actor, event_id, attrs), to: Management
  defdelegate update_sponsor(actor, event_id, sponsor_id, attrs), to: Management
  defdelegate archive_sponsor(actor, event_id, sponsor_id), to: Management
  defdelegate create_sponsor_placement(actor, event_id, sponsor_id, target), to: Management
  defdelegate publish_sponsor_placement(actor, event_id, placement_id), to: Management
  defdelegate archive_sponsor_placement(actor, event_id, placement_id), to: Management
  defdelegate published_content(actor, event_id, target), to: Management
end
