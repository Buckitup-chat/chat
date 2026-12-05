defmodule ChatWeb.MainLive.Admin.GithubFirmwareReleases do
  @moduledoc """
  Picks the firmware asset of each GitHub release for `GithubFirmwareUpgradeForm`.

  A `.fw.enc` with a known key wins over a plain `.fw`; releases with neither are dropped.
  """

  alias Chat.Firmware.Crypt
  alias Chat.Firmware.Keys

  @type release :: %{tag: String.t(), url: String.t(), key_id: String.t() | nil}

  @spec parse([map()]) :: [release()]
  def parse(releases) do
    releases
    |> Enum.map(&parse_release/1)
    |> Enum.reject(&is_nil/1)
  end

  @spec label(release()) :: String.t()
  def label(%{tag: tag, key_id: nil}), do: tag
  def label(%{tag: tag, key_id: key_id}), do: "#{tag} (encrypted, key #{key_id})"

  # Encrypted asset wins over plain one: `false < true` puts key_id-bearing assets first
  defp parse_release(%{"tag_name" => tag, "assets" => assets}) do
    assets
    |> Enum.map(&fw_asset/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.min_by(&is_nil(&1.key_id), fn -> nil end)
    |> case do
      nil -> nil
      asset -> Map.put(asset, :tag, tag)
    end
  end

  defp parse_release(_), do: nil

  defp fw_asset(%{"name" => name, "browser_download_url" => url}) do
    cond do
      String.ends_with?(name, ".fw.enc") -> encrypted_asset(name, url)
      String.ends_with?(name, ".fw") -> %{url: url, key_id: nil}
      true -> nil
    end
  end

  defp fw_asset(_), do: nil

  defp encrypted_asset(name, url) do
    with {:ok, %{key_id: key_id, version: version}} <- Crypt.parse_asset_name(name),
         {:known_key, true} <- {:known_key, Keys.known?(key_id)} do
      %{url: url, key_id: key_id, version: version}
    else
      _ -> nil
    end
  end
end
