defmodule Chat.Firmware.DownloadTest do
  use ExUnit.Case, async: false

  import Support.Rewire

  alias Chat.Firmware
  alias Chat.Firmware.Crypt
  alias Chat.Firmware.Download
  alias Chat.Firmware.DownloadTokens
  alias Chat.Storage.Unit

  @fixture "test/fixtures/firmware/platform.0.0.1.630dcd.fw.enc"
  @fixture_plain "test/fixtures/firmware/sample.fw"

  @moduletag :tmp_dir

  defmodule ReqMock do
    # A redirect body comes first, like GitHub's asset URL; it must not reach the file
    def get!("file://" <> path, opts) do
      false = Keyword.fetch!(opts, :retry)
      into = Keyword.fetch!(opts, :into)
      {:cont, _} = into.({:data, "<html>redirect</html>"}, {nil, %Req.Response{status: 302}})

      data = File.read!(path)
      resp = %Req.Response{status: 200, headers: %{"content-length" => ["#{byte_size(data)}"]}}

      data
      |> :binary.bin_to_list()
      |> Enum.chunk_every(100)
      |> Enum.reduce({nil, resp}, fn chunk, acc ->
        {:cont, acc} = into.({:data, :binary.list_to_bin(chunk)}, acc)
        acc
      end)
      |> elem(1)
    end

    def get!("https://missing.test/" <> _, _opts), do: %Req.Response{status: 404}
    def get!(_url, _opts), do: raise("connection refused")
  end

  defmodule NoSpace do
    def path_available(_path), do: {:ok, 1024}
  end

  defmodule UnknownSpace do
    def path_available(_path), do: {:error, :df_failed}
  end

  defmodule SpaceCrash do
    def path_available(_path), do: raise("boom")
  end

  rewire(Download, [{Req, ReqMock}])

  setup do
    Firmware.sweep()
    on_exit(&Firmware.sweep/0)
  end

  test "decrypts the release and serves it under a token" do
    assert {:ok, token} = Download.run(release(@fixture), &send(self(), {:progress, &1}))

    assert {:ok, %{path: path, filename: "platform.0.0.1.fw"}} = DownloadTokens.take(token)
    assert File.read!(path) == File.read!(@fixture_plain)
    assert Path.dirname(path) == Firmware.tmp_dir()
    assert_received {:progress, 100}
    assert File.ls!(Firmware.download_dir()) == []
  end

  test "unknown key and corrupt file leave no files", %{tmp_dir: dir} do
    unknown = Path.join(dir, "unknown.fw.enc")
    Crypt.encrypt_file(@fixture_plain, unknown, :crypto.strong_rand_bytes(32))

    corrupt = Path.join(dir, "corrupt.fw.enc")
    <<head::binary-size(60), byte, rest::binary>> = File.read!(@fixture)
    File.write!(corrupt, <<head::binary, Bitwise.bxor(byte, 1), rest::binary>>)

    assert {:error, {:unknown_key, _}} = Download.run(release(unknown), & &1)
    assert {:error, :corrupt} = Download.run(release(corrupt), & &1)
    assert no_files_left?()
  end

  test "download failures are reported" do
    assert {:error, :download_failed} =
             Download.run(%{url: "https://missing.test/x", version: "1"}, & &1)

    assert {:error, :download_failed} =
             Download.run(%{url: "https://down.test", version: "1"}, & &1)

    assert no_files_left?()
  end

  test "not enough tmp space decrypts nothing" do
    download = rewire(Download, [{Req, ReqMock}, {Chat.Db.Maintenance, NoSpace}])

    assert {:error, :no_tmp_space} = download.run(release(@fixture), & &1)
    assert no_files_left?()
  end

  test "unknown tmp space decrypts nothing" do
    download = rewire(Download, [{Req, ReqMock}, {Chat.Db.Maintenance, UnknownSpace}])

    assert {:error, :no_tmp_space} = download.run(release(@fixture), & &1)
    assert no_files_left?()
  end

  @tag :capture_log
  test "a crash is reported, frees the lock and leaves no files" do
    download = rewire(Download, [{Req, ReqMock}, {Chat.Db.Maintenance, SpaceCrash}])

    assert {:error, :crashed} = download.run(release(@fixture), & &1)
    assert :ok = DownloadTokens.acquire()
    assert :ok = DownloadTokens.release()
    assert no_files_left?()
  end

  test "the .fw.enc goes to the internal unit unless configured" do
    assert Firmware.download_dir() == Unit.internal() |> Unit.path(:firmware)
  end

  test "a second run is rejected while one is in progress" do
    :ok = DownloadTokens.acquire()

    assert {:error, :busy} =
             Task.async(fn -> Download.run(release(@fixture), & &1) end) |> Task.await()

    :ok = DownloadTokens.release()
  end

  defp release(path), do: %{url: "file://" <> Path.expand(path), version: "0.0.1"}

  defp no_files_left? do
    [Firmware.download_dir(), Firmware.tmp_dir()]
    |> Enum.all?(&(File.ls(&1) in [{:ok, []}, {:error, :enoent}]))
  end
end
