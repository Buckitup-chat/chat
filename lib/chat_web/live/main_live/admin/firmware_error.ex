defmodule ChatWeb.MainLive.Admin.FirmwareError do
  @moduledoc """
  Readable texts for firmware upgrade failures reported by the platform,
  shared by the upload and GitHub upgrade forms.

  Reasons match `Chat.Firmware.Crypt.decrypt_file/3` and `Chat.Firmware.Download` errors.
  """

  @spec message(term()) :: String.t()
  def message(reason), do: "Upgrade failed: " <> describe(reason)

  @doc "Errors of `Chat.Firmware.Download`."
  @spec download_message(term()) :: String.t()
  def download_message(reason), do: "Download failed: " <> describe(reason)

  defp describe({:unknown_key, key_id}),
    do: "firmware is encrypted with an unknown key (#{key_id})"

  defp describe(:unknown_key), do: "firmware is encrypted with an unknown key"
  defp describe(:corrupt), do: "firmware file is corrupt or was tampered with"
  defp describe(:truncated), do: "firmware file is incomplete"
  defp describe(:bad_magic), do: "file is not an encrypted BuckitUp firmware"
  defp describe(:unsupported_version), do: "encrypted firmware format is not supported"
  defp describe(:busy), do: "another firmware download is in progress, try again later"
  defp describe(:crashed), do: "unexpected error, see the logs"
  defp describe(:download_failed), do: "could not download the release"
  defp describe(:no_download_space), do: "not enough free space to download the firmware"
  defp describe(:no_tmp_space), do: "not enough free space to decrypt the firmware"
  defp describe(:decrypt_failed), do: "could not write the decrypted firmware"
  defp describe(reason), do: inspect(reason)
end
