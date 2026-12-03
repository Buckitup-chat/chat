defmodule ChatWeb.FirmwareDownloadControllerTest do
  use ChatWeb.ConnCase, async: true

  alias Chat.Firmware.DownloadTokens

  @moduletag :tmp_dir

  test "serves the file once as an attachment, then removes it", %{conn: conn, tmp_dir: dir} do
    path = Path.join(dir, "plain.fw")
    File.write!(path, "plain firmware bytes")
    token = DownloadTokens.put(path, "platform.1.2.3.fw")

    conn = get(conn, ~p"/admin/firmware/#{token}")

    assert conn.status == 200
    assert conn.resp_body == "plain firmware bytes"

    assert get_resp_header(conn, "content-disposition") == [
             ~S(attachment; filename="platform.1.2.3.fw")
           ]

    refute File.exists?(path)
    assert build_conn() |> get(~p"/admin/firmware/#{token}") |> response(410)
  end

  test "unknown or expired token is gone", %{conn: conn, tmp_dir: dir} do
    path = Path.join(dir, "old.fw")
    File.write!(path, "x")
    expired = DownloadTokens.put(path, "platform.fw", 0)

    assert conn |> get(~p"/admin/firmware/#{expired}") |> response(410)
    assert build_conn() |> get(~p"/admin/firmware/nope") |> response(410)
    refute File.exists?(path)
  end
end
