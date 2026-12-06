defmodule Chat.Firmware do
  @moduledoc """
  Working dirs of the admin "download decrypted firmware" flow (`Chat.Firmware.Download`).

  The `.fw.enc` is downloaded to `download_dir/0`: the `:firmware` dir of the internal
  storage unit (`/root/db/firmware` on device, persistent), or a chat-owned subdir of
  `config :chat, :firmware_download_dir` when set. The plain `.fw` is written only to
  `tmp_dir/0`: a chat-owned subdir of `config :chat, :firmware_tmp_dir`, default
  `System.tmp_dir!/0` (tmpfs `/tmp` on device). `sweep/0` wipes both whole.
  """

  require Logger

  alias Chat.Storage.Unit

  @enc_subdir "buckitup_fw_enc"
  @plain_subdir "buckitup_fw_plain"

  @spec download_dir() :: Path.t()
  def download_dir do
    case Application.get_env(:chat, :firmware_download_dir) do
      nil -> Unit.internal() |> Unit.path(:firmware)
      dir -> Path.join(dir, @enc_subdir)
    end
  end

  @spec tmp_dir() :: Path.t()
  def tmp_dir do
    (Application.get_env(:chat, :firmware_tmp_dir) || System.tmp_dir!())
    |> Path.join(@plain_subdir)
  end

  @doc """
  Removes leftovers of previous runs. Tokens are in ETS, so nothing survives a restart.
  Never raises: it runs on application start.
  """
  @spec sweep() :: :ok
  def sweep do
    [download_dir(), tmp_dir()]
    |> Enum.each(fn dir ->
      case File.rm_rf(dir) do
        {:ok, _} -> :ok
        {:error, reason, file} -> Logger.warning("Firmware sweep of #{file}: #{inspect(reason)}")
      end
    end)
  rescue
    error -> Logger.warning("Firmware sweep failed: #{Exception.message(error)}")
  end
end
