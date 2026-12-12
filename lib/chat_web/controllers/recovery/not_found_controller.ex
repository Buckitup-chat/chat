defmodule ChatWeb.Recovery.NotFoundController do
  @moduledoc "JSON answers for `/recovery` paths that no recovery service serves"

  use ChatWeb, :controller

  def show(conn, _params) do
    conn
    |> put_status(404)
    |> json(%{error: "not_found"})
  end

  def options(conn, _params), do: send_resp(conn, 204, "")
end
