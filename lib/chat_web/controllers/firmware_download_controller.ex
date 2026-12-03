defmodule ChatWeb.FirmwareDownloadController do
  @moduledoc """
  Serves a decrypted firmware once, by a token from `Chat.Firmware.DownloadTokens`.

  The route is outside the admin LiveView gate: the random, single-use, 10-minute token
  is the authorization. Tokens are only created from the admin panel, and the path never
  comes from the request. The file is removed after it is sent.
  """

  use ChatWeb, :controller

  alias Chat.Firmware.DownloadTokens

  @chunk_size 64 * 1024

  def show(conn, %{"token" => token}) do
    with {:ok, %{path: path, filename: filename}} <- DownloadTokens.take(token),
         {:file, true} <- {:file, File.regular?(path)} do
      serve(conn, path, filename)
    else
      _ -> gone(conn)
    end
  end

  defp serve(conn, path, filename) do
    conn
    |> put_resp_content_type("application/octet-stream")
    |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
    |> send_chunked(200)
    |> stream_file(path)
  after
    File.rm(path)
  end

  defp stream_file(conn, path) do
    path
    |> File.stream!(@chunk_size)
    |> Enum.reduce_while(conn, fn data, conn ->
      case chunk(conn, data) do
        {:ok, conn} -> {:cont, conn}
        {:error, _} -> {:halt, conn}
      end
    end)
  end

  defp gone(conn) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(:gone, "This firmware download link has expired or was already used")
  end
end
