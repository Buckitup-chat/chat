defmodule ChatWeb.Plugs.JsonParsers do
  @moduledoc """
  `Plug.Parsers` that answers a malformed body with a JSON 400 instead of
  raising.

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
    Plug.Parsers.ParseError ->
      conn
      |> put_status(400)
      |> json(%{error: "malformed_body"})
      |> halt()
  end
end
