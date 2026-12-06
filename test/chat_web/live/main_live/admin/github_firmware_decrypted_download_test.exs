defmodule ChatWebTest.MainLive.Admin.GithubFirmwareDecryptedDownloadTest do
  use ChatWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import LiveIsolatedComponent
  import Support.Rewire
  import Support.RetryHelper

  alias Chat.Firmware.DownloadTokens
  alias ChatWeb.MainLive.Admin.GithubFirmwareUpgradeForm

  defmodule ReqMock do
    def get!(_url, _opts \\ []) do
      %Req.Response{
        status: 200,
        body: [
          %{"tag_name" => "v0.3.2", "assets" => [asset("platform.0.3.2.630dcd.fw.enc")]},
          %{"tag_name" => "v0.3.1", "assets" => [asset("platform.v0.3.1.fw")]}
        ]
      }
    end

    defp asset(name),
      do: %{"name" => name, "browser_download_url" => "https://example.test/#{name}"}
  end

  defmodule DownloadMock do
    def run(%{version: "0.3.2"}, on_progress) do
      on_progress.(40)
      {:ok, "tok123"}
    end
  end

  defmodule SlowDownloadMock do
    def run(_release, on_progress) do
      on_progress.(40)
      Process.sleep(1000)
      {:error, :busy}
    end
  end

  defmodule LateDownloadMock do
    @path Path.join(System.tmp_dir!(), "late_download_mock.fw")

    def path, do: @path

    def run(_release, _on_progress) do
      File.write!(@path, "plain firmware")
      Process.sleep(300)
      {:ok, DownloadTokens.put(@path, "platform.fw")}
    end
  end

  defmodule FailingDownloadMock do
    def run(_release, _on_progress), do: {:error, :no_tmp_space}
  end

  rewire(GithubFirmwareUpgradeForm, [{Req, ReqMock}, {Chat.Firmware.Download, DownloadMock}])

  test "encrypted release offers decrypted download and links the token" do
    view = mount_form(GithubFirmwareUpgradeForm)

    view |> element("button", "Download decrypted") |> render_click()

    retry_until(2000, fn ->
      assert has_element?(view, ~S(a[href="/admin/firmware/tok123"]), "Save platform.0.3.2.fw")
    end)

    view |> element("button", "Back") |> render_click()
    assert has_element?(view, "button", "Download decrypted")
  end

  test "progress is shown while decrypting" do
    view =
      GithubFirmwareUpgradeForm
      |> rewire([{Req, ReqMock}, {Chat.Firmware.Download, SlowDownloadMock}])
      |> mount_form()

    view |> element("button", "Download decrypted") |> render_click()

    retry_until(2000, fn ->
      html = render(view)
      assert html =~ "Downloading and decrypting firmware..."
      assert html =~ "40%"
    end)
  end

  test "back while decrypting drops the late result and its file" do
    view =
      GithubFirmwareUpgradeForm
      |> rewire([{Req, ReqMock}, {Chat.Firmware.Download, LateDownloadMock}])
      |> mount_form()

    view |> element("button", "Download decrypted") |> render_click()
    retry_until(2000, fn -> assert File.exists?(LateDownloadMock.path()) end)
    view |> element("button", "Back") |> render_click()

    retry_until(2000, fn -> refute File.exists?(LateDownloadMock.path()) end)
    assert has_element?(view, "button", "Download decrypted")
  end

  test "plain release only links its asset" do
    view = mount_form(GithubFirmwareUpgradeForm)
    view |> form("form", %{"release" => "v0.3.1"}) |> render_change()

    refute has_element?(view, "button", "Download decrypted")
    assert has_element?(view, ~S(a[href="https://example.test/platform.v0.3.1.fw"]), "Download")
  end

  test "download errors are readable" do
    view =
      GithubFirmwareUpgradeForm
      |> rewire([{Req, ReqMock}, {Chat.Firmware.Download, FailingDownloadMock}])
      |> mount_form()

    view |> element("button", "Download decrypted") |> render_click()

    retry_until(2000, fn ->
      assert render(view) =~ "Download failed: not enough free space to decrypt the firmware"
    end)
  end

  defp mount_form(module) do
    {:ok, view, _html} =
      live_isolated_component(module, assigns: %{id: :github_firmware_upgrade_form})

    retry_until(2000, fn -> assert render(view) =~ "v0.3.2" end)
    view
  end
end
