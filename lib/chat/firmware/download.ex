defmodule Chat.Firmware.Download do
  @moduledoc """
  Admin "download decrypted firmware": fetch a release's `.fw.enc` into
  `Chat.Firmware.download_dir/0`, decrypt it into `Chat.Firmware.tmp_dir/0` and register
  a single-use token served by `ChatWeb.FirmwareDownloadController`.

  One run at a time. The `.fw.enc` is always removed; the plain `.fw` is removed on every
  failure, and after download or on expiry by `Chat.Firmware.DownloadTokens`. `run/2`
  never raises: a crash is logged and reported as `{:error, :crashed}`.
  """

  require Logger

  alias Chat.Db.Maintenance
  alias Chat.Firmware
  alias Chat.Firmware.Crypt
  alias Chat.Firmware.DownloadTokens
  alias Chat.Firmware.Keys

  @space_margin 20 * 1024 * 1024

  @type error ::
          :busy
          | :crashed
          | :download_failed
          | :no_download_space
          | :no_tmp_space
          | :decrypt_failed
          | Crypt.decrypt_error()

  @spec run(%{url: String.t(), version: String.t()}, (0..100 -> any())) ::
          {:ok, String.t()} | {:error, error()}
  def run(release, on_progress) do
    with :ok <- DownloadTokens.acquire() do
      try do
        decrypt_release(release, on_progress)
      after
        DownloadTokens.release()
      end
    end
  catch
    kind, reason ->
      Logger.error(
        "Firmware download crashed: " <> Exception.format(kind, reason, __STACKTRACE__)
      )

      {:error, :crashed}
  end

  defp decrypt_release(%{url: url, version: version}, on_progress) do
    with {:ok, plain} <- fetch_and_decrypt(url, work_paths(), on_progress) do
      {:ok, DownloadTokens.put(plain, filename(version))}
    end
  end

  defp work_paths do
    name = 16 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    %{
      enc: Path.join(Firmware.download_dir(), name <> ".fw.enc"),
      plain: Path.join(Firmware.tmp_dir(), name <> ".fw")
    }
  end

  defp fetch_and_decrypt(url, %{enc: enc, plain: plain}, on_progress) do
    with :ok <- fetch(url, enc, on_progress),
         :ok <- check_tmp_space(enc) do
      decrypt(enc, plain)
    end
    |> tap(fn
      {:ok, _} -> :ok
      _error -> File.rm(plain)
    end)
  after
    File.rm(enc)
  end

  defp fetch(url, path, on_progress) do
    File.mkdir_p!(Path.dirname(path))

    path
    |> File.open!([:write, :binary], fn file ->
      # No retries: every attempt would stream into the same file
      Req.get!(url,
        headers: [{"user-agent", "BuckitUp-Chat"}],
        retry: false,
        into: fn {:data, chunk}, acc -> write_chunk(file, chunk, acc, on_progress) end
      )
    end)
    |> case do
      %Req.Response{status: 200} = resp ->
        case Req.Response.get_private(resp, :write_error) do
          nil -> :ok
          reason -> {:error, reason}
        end

      _ ->
        {:error, :download_failed}
    end
  rescue
    _ -> {:error, :download_failed}
  end

  # Only the 200 body is the firmware: bodies of redirects and error responses are skipped.
  # `:file.write/2` returns write errors (e.g. `:enospc`), `IO.binwrite/2` raises them.
  defp write_chunk(file, chunk, {req, resp}, on_progress) do
    cond do
      resp.status != 200 ->
        {:cont, {req, resp}}

      :file.write(file, chunk) == :ok ->
        {:cont, {req, track_progress(resp, byte_size(chunk), on_progress)}}

      true ->
        {:halt, {req, Req.Response.put_private(resp, :write_error, :no_download_space)}}
    end
  end

  defp track_progress(resp, chunk_size, on_progress) do
    total = content_length(resp)
    before = Req.Response.get_private(resp, :received, 0)
    received = before + chunk_size

    if total > 0 and percent(before, total) < percent(received, total),
      do: on_progress.(percent(received, total))

    Req.Response.put_private(resp, :received, received)
  end

  defp percent(bytes, total), do: min(div(bytes * 100, total), 100)

  defp content_length(resp) do
    case Req.Response.get_header(resp, "content-length") do
      [value | _] -> String.to_integer(value)
      [] -> 0
    end
  end

  defp check_tmp_space(enc) do
    dir = Firmware.tmp_dir()
    File.mkdir_p!(dir)
    needed = File.stat!(enc).size + @space_margin

    # Unknown free space counts as not enough: the plain file goes to RAM on device
    case Maintenance.path_available(dir) do
      {:ok, free} when free >= needed -> :ok
      _ -> {:error, :no_tmp_space}
    end
  end

  defp decrypt(enc, plain) do
    Crypt.decrypt_file(enc, plain, Keys.all())
  rescue
    _ -> {:error, :decrypt_failed}
  end

  defp filename(version), do: "platform.#{String.replace(version, ~r/[^\w.\-]/, "_")}.fw"
end
