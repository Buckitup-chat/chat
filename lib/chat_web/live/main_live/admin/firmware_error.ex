defmodule ChatWeb.MainLive.Admin.FirmwareError do
  @moduledoc """
  Readable texts for firmware upgrade failures reported by the platform,
  shared by the upload and GitHub upgrade forms.

  Reasons match `Chat.Firmware.Crypt.decrypt_file/3` errors.
  """

  @spec message(term()) :: String.t()
  def message(reason), do: "Upgrade failed: " <> describe(reason)

  defp describe({:unknown_key, key_id}),
    do: "firmware is encrypted with an unknown key (#{key_id})"

  defp describe(:unknown_key), do: "firmware is encrypted with an unknown key"
  defp describe(:corrupt), do: "firmware file is corrupt or was tampered with"
  defp describe(:truncated), do: "firmware file is incomplete"
  defp describe(:bad_magic), do: "file is not an encrypted BuckitUp firmware"
  defp describe(:unsupported_version), do: "encrypted firmware format is not supported"
  defp describe(reason), do: inspect(reason)
end
