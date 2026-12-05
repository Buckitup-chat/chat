defmodule Chat.Firmware do
  @moduledoc """
  Working dirs of the admin "download decrypted firmware" flow (`Chat.Firmware.Download`).

  The `.fw.enc` is downloaded to `download_dir/0` (`config :chat, :firmware_download_dir`,
  `/data` on device). The plain `.fw` is written only to `tmp_dir/0`
  (`config :chat, :firmware_tmp_dir`, tmpfs `/tmp` on device). Both default to
  `System.tmp_dir!/0`. Each is a subdir owned by chat, so `sweep/0` can wipe it whole.
  """

  @enc_subdir "buckitup_fw_enc"
  @plain_subdir "buckitup_fw_plain"

  @spec download_dir() :: Path.t()
  def download_dir, do: :firmware_download_dir |> base_dir() |> Path.join(@enc_subdir)

  @spec tmp_dir() :: Path.t()
  def tmp_dir, do: :firmware_tmp_dir |> base_dir() |> Path.join(@plain_subdir)

  @doc "Removes leftovers of previous runs. Tokens are in ETS, so nothing survives a restart."
  @spec sweep() :: :ok
  def sweep do
    [download_dir(), tmp_dir()]
    |> Enum.each(&File.rm_rf!/1)
  end

  defp base_dir(key), do: Application.get_env(:chat, key) || System.tmp_dir!()
end
