defmodule ChatWeb.Plugs.JsonParsersTest do
  @moduledoc "Over a real listener: `Plug.Test` limits a body differently from Cowboy"

  use ExUnit.Case, async: true

  @limit 64 * 1024

  defmodule Echo do
    @moduledoc false

    use Plug.Builder

    plug ChatWeb.Plugs.JsonParsers,
      parsers: [:json],
      length: 64 * 1024,
      pass: ["*/*"],
      json_decoder: Jason

    plug :answer_size

    def answer_size(conn, _opts),
      do: Phoenix.Controller.json(conn, %{size: byte_size(conn.body_params["pad"])})
  end

  setup_all do
    start_supervised!({Plug.Cowboy, scheme: :http, plug: Echo, options: [port: 0, ref: Echo]})

    %{url: "http://127.0.0.1:#{:ranch.get_port(Echo)}"}
  end

  test "a body of exactly the limit passes, one byte more does not", %{url: url} do
    assert {200, %{"size" => _}} = post_json(url, body_of(@limit))
    assert {413, %{"error" => "too_large"}} == post_json(url, body_of(@limit + 1))
  end

  test "a body well over the limit is refused, with a declared length and chunked", %{url: url} do
    body = body_of(100_000)

    assert {413, %{"error" => "too_large"}} == post_json(url, body)
    assert {413, %{"error" => "too_large"}} == post_json(url, in_chunks(body))
  end

  test "a chunked body of exactly the limit passes", %{url: url} do
    assert {200, %{"size" => _}} = post_json(url, @limit |> body_of() |> in_chunks())
  end

  defp body_of(size) do
    empty = Jason.encode!(%{pad: ""})

    Jason.encode!(%{pad: String.duplicate("a", size - byte_size(empty))})
  end

  # Req sends an enumerable with `Transfer-Encoding: chunked`
  defp in_chunks(body), do: Stream.unfold(body, &next_chunk/1)

  defp next_chunk(""), do: nil
  defp next_chunk(<<chunk::binary-size(8192), rest::binary>>), do: {chunk, rest}
  defp next_chunk(rest), do: {rest, ""}

  # A connection of its own: Cowboy closes one whose chunked body it refused,
  # and Req could take that one from its pool for the next request
  defp post_json(url, body) do
    headers = [content_type: "application/json", connection: "close"]
    response = Req.post!(url, body: body, headers: headers, retry: false)

    {response.status, response.body}
  end
end
