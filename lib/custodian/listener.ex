defmodule Custodian.Listener do
  @moduledoc """
  The localhost endpoint of a node in its own process: `POST /call` with
  `{"op", "args"}` runs `Custodian.Local.call/2` and answers its result as
  JSON, always `200` (`Custodian.Remote` decodes it).

  It takes no credentials, and needs none: a process on this host that calls it
  cannot make itself the owner, as `RECOVERY_NODE_OWNER` names whose endorsement
  counts (`Custodian.Owner`), and everything else it runs is already public
  through `/recovery/node/*`. It listens on `127.0.0.1` only.
  """

  use Plug.Router

  alias Custodian.Local

  @ops Map.new(~W(health info deposit release holding draft endorse)a, &{Atom.to_string(&1), &1})

  plug :match
  plug Plug.Parsers, parsers: [:json], json_decoder: Jason, length: 1_000_000
  plug :dispatch

  @doc "Listens on `127.0.0.1:port`; port `0` picks a free one, see `port/0`"
  def child_spec(opts) do
    [
      scheme: :http,
      plug: __MODULE__,
      options: [ip: {127, 0, 0, 1}, port: Keyword.fetch!(opts, :port), ref: __MODULE__]
    ]
    |> Plug.Cowboy.child_spec()
    |> Supervisor.child_spec(id: __MODULE__)
  end

  @doc "The port it listens on"
  def port, do: :ranch.get_port(__MODULE__)

  post "/call" do
    case conn.body_params do
      %{"op" => op, "args" => %{} = args} when is_map_key(@ops, op) ->
        result = @ops |> Map.fetch!(op) |> Local.call(args)
        send_json(conn, 200, to_json(result))

      _ ->
        send_json(conn, 400, %{error: "malformed"})
    end
  end

  match _ do
    send_json(conn, 404, %{error: "not_found"})
  end

  defp to_json(result) do
    case result do
      {:ok, answer} -> %{ok: answer}
      {:error, kind, reason} -> %{error: kind, reason: reason}
    end
  end

  defp send_json(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(body))
  end
end
