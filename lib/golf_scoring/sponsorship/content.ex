defmodule GolfScoring.Sponsorship.Content do
  @moduledoc "Structured display data for escaped text and HEEx attributes. No media fetches."

  def invalid_url_field(attrs) do
    Enum.find([:destination_url, :media_url], fn key ->
      url = Map.get(attrs, key)
      not is_nil(url) and not https?(url)
    end)
  end

  def display(sponsor) do
    %{
      name: sponsor.name,
      description: sponsor.description,
      link: link(sponsor.destination_url),
      image: image(sponsor.media_url, sponsor.name)
    }
  end

  defp link(url) do
    if https?(url), do: %{href: url, rel: "noreferrer noopener", referrerpolicy: "no-referrer"}
  end

  defp image(url, name) do
    if https?(url), do: %{src: url, alt: name, loading: "lazy", referrerpolicy: "no-referrer"}
  end

  defp https?(url) when is_binary(url) do
    with false <- String.contains?(url, ["\\", "<", ">"]),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil, port: port}} <- URI.new(url) do
      is_binary(host) and host != "" and port in 1..65_535
    else
      _ -> false
    end
  end

  defp https?(_), do: false
end
