defmodule ChatWeb.Plugs.JsonParsers do
  @moduledoc """
  `Plug.Parsers` that answers a malformed body with a JSON 400, and one over
  its `:length` with a JSON 413, instead of raising.

  A raise is rendered on the conn from before the pipeline, so the answer
  lacks the CORS headers set earlier and a cross-origin `fetch` sees only a
  network failure. Takes the options of `Plug.Parsers`, with `:length` required.

  Cowboy does not compare a body that arrives in one read with `:length`, so
  `read_body/2` measures it.
  """

  import Phoenix.Controller, only: [json: 2]
  import Plug.Conn, only: [halt: 1, put_status: 2]

  def init(opts) do
    opts
    |> Keyword.merge(
      read_length: Keyword.fetch!(opts, :length),
      body_reader: {__MODULE__, :read_body, []}
    )
    |> Plug.Parsers.init()
  end

  def call(conn, opts) do
    Plug.Parsers.call(conn, opts)
  rescue
    Plug.Parsers.ParseError -> conn |> refuse(400, "malformed_body")
    Plug.Parsers.RequestTooLargeError -> conn |> refuse(413, "too_large")
  end

  @doc "`Plug.Conn.read_body/2`, where a body over `:length` is never `:ok`"
  def read_body(conn, opts) do
    limit = Keyword.fetch!(opts, :length)

    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} when byte_size(body) > limit -> {:more, body, conn}
      result -> result
    end
  end

  defp refuse(conn, status, error) do
    conn
    |> put_status(status)
    |> json(%{error: error})
    |> halt()
  end
end
