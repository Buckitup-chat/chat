defmodule ChatWeb.Plugs.JsonParsers do
  @moduledoc """
  `Plug.Parsers` that answers a malformed body with a JSON 400, and one over
  its `:length` with a JSON 413, instead of raising.

  A raise is rendered on the conn from before the pipeline, so the answer
  lacks the CORS headers set earlier and a cross-origin `fetch` sees only a
  network failure. Takes the options of `Plug.Parsers`.
  """

  import Phoenix.Controller, only: [json: 2]
  import Plug.Conn, only: [halt: 1, put_status: 2]

  def init(opts), do: Plug.Parsers.init(opts)

  def call(conn, opts) do
    Plug.Parsers.call(conn, opts)
  rescue
    Plug.Parsers.ParseError -> conn |> refuse(400, "malformed_body")
    Plug.Parsers.RequestTooLargeError -> conn |> refuse(413, "too_large")
  end

  defp refuse(conn, status, error) do
    conn
    |> put_status(status)
    |> json(%{error: error})
    |> halt()
  end
end
