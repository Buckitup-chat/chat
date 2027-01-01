defmodule ChatWeb.Recovery.ReadController do
  @moduledoc """
  `/recovery/api/*`: the read API over this server's index of the recovery
  contracts (`Chat.Recovery.ReadApi`).

  Paths, bodies and error answers are those of the TypeScript read API, so that
  a client may use either.
  """

  use ChatWeb, :controller

  alias Chat.Recovery.OwnerProof
  alias Chat.Recovery.ReadApi
  alias Plug.Conn.Status

  @bytes32 ~r/\A0x[0-9a-fA-F]{64}\z/
  @address ~r/\A0x[0-9a-f]{40}\z/i

  def health(conn, _params), do: json(conn, ReadApi.health())

  def secrets(conn, params) do
    case params do
      %{"owner" => "" <> owner} when owner != "" -> conn |> answer(ReadApi.secrets(owner))
      _ -> conn |> refuse(400, "owner query param is required")
    end
  end

  def secret(conn, %{"id" => id}),
    do: conn |> answer(ReadApi.secret(id), "Secret not found in index")

  def guardians(conn, %{"id" => id}), do: conn |> answer(ReadApi.guardians(id))

  def share(conn, %{"id" => id, "stealth_address" => address}) do
    case invalid_address("stealthAddress", address) ++ invalid_id(id) do
      [] -> conn |> answer(ReadApi.share(id, address), "Secret not found on chain")
      messages -> conn |> refuse(400, messages)
    end
  end

  def can_decrypt(conn, %{"id" => id} = params) do
    case invalid_id(id) ++ invalid_address("account", params["account"]) do
      [] -> conn |> answer(ReadApi.can_decrypt(id, params["account"]))
      messages -> conn |> refuse(400, messages)
    end
  end

  def round_state(conn, %{"id" => id}) do
    case invalid_id(id) do
      [] -> conn |> answer(ReadApi.round_state(id), "Secret not found on chain")
      messages -> conn |> refuse(400, messages)
    end
  end

  def meta_address(conn, params) do
    case {params["wallet"], params["scheme"] || "0"} do
      {"" <> wallet, "" <> scheme} when wallet != "" ->
        conn |> answer(ReadApi.meta_address(wallet, scheme), "Meta-address not found")

      {"" <> wallet, _} when wallet != "" ->
        conn |> refuse(400, "scheme must be a string")

      _ ->
        conn |> refuse(400, "wallet query param is required")
    end
  end

  @doc "Alerts for the app, to the wallet's owner only: `wallet`, `ts` and `sig` prove it"
  def alerts(conn, params) do
    with {:wallet, "" <> wallet} <- {:wallet, params["wallet"]},
         [] <- invalid_address("wallet", wallet),
         {:sig, "" <> sig} when sig != "" <- {:sig, params["sig"]},
         {:ts, {ts, ""}} <- {:ts, unix_seconds(params["ts"])},
         :ok <- OwnerProof.check_read(wallet, ts, sig) do
      conn |> answer(ReadApi.alerts(wallet))
    else
      {:wallet, _} -> conn |> refuse(400, "wallet is required")
      [_ | _] = messages -> conn |> refuse(400, messages)
      {:sig, _} -> conn |> refuse(400, "sig is required")
      {:ts, _} -> conn |> refuse(401, "ts must be unix seconds")
      {:error, reason} -> conn |> refuse(401, reason)
    end
  end

  def events(conn, params) do
    with {:ok, limit} <- limit(params["limit"]),
         {:ok, id} <- filter(params["id"]),
         {:ok, name} <- filter(params["name"]) do
      conn |> answer(ReadApi.events(id: id, name: name, limit: limit))
    else
      :error -> conn |> refuse(400, "id and name must be strings, limit a positive integer")
    end
  end

  defp unix_seconds("" <> digits), do: Integer.parse(digits)
  defp unix_seconds(_), do: :error

  defp filter(value) do
    case value do
      empty when empty in [nil, ""] -> {:ok, nil}
      "" <> _ -> {:ok, value}
      _ -> :error
    end
  end

  defp limit(value) do
    with {:ok, "" <> digits} <- filter(value),
         {number, ""} when number > 0 <- Integer.parse(digits) do
      {:ok, number}
    else
      {:ok, nil} -> {:ok, nil}
      _ -> :error
    end
  end

  defp invalid_id(id) do
    if id =~ @bytes32, do: [], else: ["id must be a 0x-prefixed 32-byte hex string"]
  end

  defp invalid_address(name, value) do
    if is_binary(value) and value =~ @address,
      do: [],
      else: ["#{name} must be an Ethereum address"]
  end

  defp answer(conn, result, not_found \\ "Not found") do
    case result do
      {:ok, body} -> json(conn, body)
      {:error, :not_found} -> conn |> refuse(404, not_found)
      {:error, :bad_answer} -> conn |> refuse(502, "Unusable answer from the chain's RPC")
      {:error, :unreachable} -> conn |> refuse(503, "The chain is unreachable")
      {:error, :not_indexed} -> conn |> refuse(503, "Not indexed yet")
      {:error, :catching_up} -> conn |> refuse(503, "The index is catching up")
      {:error, :not_configured} -> conn |> refuse(503, "No recovery contracts configured")
    end
  end

  defp refuse(conn, status, message) do
    conn
    |> put_status(status)
    |> json(%{
      statusCode: status,
      error: Status.reason_phrase(status),
      message: message
    })
  end
end
