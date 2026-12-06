defmodule Chat.Firmware.DownloadTokensTest do
  use ExUnit.Case, async: false

  alias Chat.Firmware.DownloadTokens

  @moduletag :tmp_dir

  test "token is single use and carries path and filename", %{tmp_dir: dir} do
    path = write(dir, "a.fw")
    token = DownloadTokens.put(path, "platform.1.0.fw")

    assert byte_size(token) == 43
    assert {:ok, %{path: ^path, filename: "platform.1.0.fw"}} = DownloadTokens.take(token)
    assert :error == DownloadTokens.take(token)
    assert :error == DownloadTokens.take("unknown")
  end

  test "expired token is rejected and its file removed", %{tmp_dir: dir} do
    path = write(dir, "b.fw")
    token = DownloadTokens.put(path, "platform.fw", 0)

    assert :error == DownloadTokens.take(token)
    refute File.exists?(path)
  end

  test "sweep removes expired entries and files, keeps live ones", %{tmp_dir: dir} do
    expired = write(dir, "c.fw")
    live = write(dir, "d.fw")
    expired_token = DownloadTokens.put(expired, "platform.fw", 0)
    live_token = DownloadTokens.put(live, "platform.fw")

    DownloadTokens.sweep_expired()

    refute File.exists?(expired)
    assert :error == DownloadTokens.take(expired_token)
    assert {:ok, %{path: ^live}} = DownloadTokens.take(live_token)
  end

  test "drop revokes the token and removes its file", %{tmp_dir: dir} do
    path = write(dir, "e.fw")
    token = DownloadTokens.put(path, "platform.fw")

    assert :ok == DownloadTokens.drop(token)
    refute File.exists?(path)
    assert :error == DownloadTokens.take(token)
    assert :ok == DownloadTokens.drop(nil)
  end

  test "lock allows one owner and is freed on release or exit" do
    assert :ok == DownloadTokens.acquire()
    assert {:error, :busy} == Task.async(&DownloadTokens.acquire/0) |> Task.await()
    assert :ok == DownloadTokens.release()

    owner = spawn(fn -> DownloadTokens.acquire() && Process.sleep(:infinity) end)
    Process.sleep(50)
    assert {:error, :busy} == DownloadTokens.acquire()

    Process.exit(owner, :kill)
    Process.sleep(50)
    assert :ok == DownloadTokens.acquire()
    assert :ok == DownloadTokens.release()
  end

  defp write(dir, name) do
    path = Path.join(dir, name)
    File.write!(path, "plain firmware")
    path
  end
end
