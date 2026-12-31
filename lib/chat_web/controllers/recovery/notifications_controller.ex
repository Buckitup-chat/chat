defmodule ChatWeb.Recovery.NotificationsController do
  @moduledoc """
  `/recovery/api/notifications/*`: this server's external notification
  subscriptions (`Chat.Recovery.Notifications`).

  Paths, bodies and error answers are those of the TypeScript backend, so a
  client may use either. Every request proves the wallet with a fresh
  signature (`Chat.Recovery.OwnerProof`) over a text naming what it is for.
  A server that sends nothing takes no new subscription; those it has can still
  be listed and deleted.
  """

  use ChatWeb, :controller

  alias Chat.Pq.ReadGate
  alias Chat.Recovery.Config
  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.OwnerProof
  alias Chat.TimeKeeper
  alias Plug.Conn.Status

  @address ~r/\A0x[0-9a-f]{40}\z/i
  # `r‖s‖v` as `0x` hex
  @max_sig 132
  @max_ts_digits 19

  @doc """
  `{wallet, kind, target, ts, sig}` → `201 {id, kind, secret}`; the secret, of a
  webhook only, is shown once.

  `kind: "buckitup"` takes both halves of the owner: the wallet's signature over
  the `user_hash` in `target`, and `auth: {challenge_id, signature}`, that
  account's proof as `/electric/v1/ingest` takes it.
  """
  def subscribe(conn, params) do
    with {:enabled, true} <- {:enabled, Config.enabled?(:notifications)},
         {:kind, "" <> kind} <- {:kind, params["kind"]},
         {:target, "" <> target} when target != "" <- {:target, params["target"]},
         # Before the proof, which hashes both
         :ok <- Notifications.check_request(kind, target),
         {:ok, wallet} <- prove(params, {:subscribe, kind, target}),
         :ok <- prove_account(kind, target, params["auth"]),
         {:ok, created} <- Notifications.subscribe(wallet, kind, target) do
      conn |> put_status(201) |> json(created)
    else
      {:enabled, false} -> conn |> refuse(503, "Notifications are not enabled on this server")
      {:kind, _} -> conn |> refuse(400, "kind is required")
      {:target, _} -> conn |> refuse(400, "target is required")
      {:error, refusal} -> conn |> refused(refusal)
    end
  end

  @doc "`?wallet=&ts=&sig=` → `[{id, kind, createdAt}]`; targets are never returned"
  def index(conn, params) do
    case prove(params, :read) do
      {:ok, wallet} -> conn |> json(Notifications.list(wallet))
      {:error, refusal} -> conn |> refused(refusal)
    end
  end

  @doc "`/:id?wallet=&ts=&sig=`, signed over the id → `{deleted: true}`"
  def delete(conn, %{"id" => id} = params) do
    with {:ok, wallet} <- prove(params, {:unsubscribe, id}),
         :ok <- Notifications.unsubscribe(wallet, id) do
      conn |> json(%{deleted: true})
    else
      {:error, refusal} -> conn |> refused(refusal)
    end
  end

  @doc "`{wallet, ts, sig}` → `201 {url, expiresAt}`: a one-time `t.me` link for the bot"
  def telegram_link(conn, params) do
    with {:bot, "" <> bot} <- {:bot, Telegram.Bot.username()},
         {:ok, wallet} <- prove(params, :link),
         {:ok, link} <- Telegram.Links.buy(wallet, ts!(params), bot, TimeKeeper.now_unix()) do
      conn |> put_status(201) |> json(link)
    else
      {:bot, nil} -> conn |> refuse(503, "Telegram is not configured on this server")
      {:error, refusal} -> conn |> refused(refusal)
    end
  end

  # The wallet once its signature over the text of `purpose` holds
  defp prove(params, purpose) do
    with {:wallet, "" <> wallet} <- {:wallet, params["wallet"]},
         {:address, true} <- {:address, wallet =~ @address},
         {:sig, "" <> sig} when sig != "" <- {:sig, params["sig"]},
         {:sig_size, true} <- {:sig_size, byte_size(sig) <= @max_sig},
         {:ts, {:ok, ts}} <- {:ts, unix_seconds(params["ts"])},
         :ok <- OwnerProof.check(purpose, wallet, ts, sig) do
      {:ok, wallet}
    else
      {:wallet, _} -> {:error, {:bad_request, "wallet is required"}}
      {:address, false} -> {:error, {:bad_request, "wallet must be an Ethereum address"}}
      {:sig, _} -> {:error, {:bad_request, "sig is required"}}
      {:sig_size, false} -> {:error, {:bad_request, "sig must be at most #{@max_sig} bytes"}}
      {:ts, :error} -> {:error, {:unauthorized, "ts must be unix seconds"}}
      {:error, reason} -> {:error, {:unauthorized, reason}}
    end
  end

  # A `buckitup` target is an account, which proves itself
  defp prove_account("buckitup", user_hash, auth) do
    with %{"challenge_id" => challenge_id, "signature" => signature} <- auth,
         {:ok, _sign_pkey} <- ReadGate.verify_user(user_hash, challenge_id, signature) do
      :ok
    else
      {:error, reason} -> {:error, {:unauthorized, "account not proven: #{reason}"}}
      _ -> {:error, {:unauthorized, "auth with challenge_id and signature is required"}}
    end
  end

  defp prove_account(_kind, _target, _auth), do: :ok

  defp ts!(params), do: params["ts"] |> unix_seconds() |> then(fn {:ok, ts} -> ts end)

  # A JSON body carries a number, a query a string
  defp unix_seconds(ts) when is_integer(ts) and ts >= 0, do: {:ok, ts}

  defp unix_seconds("" <> digits) when byte_size(digits) <= @max_ts_digits do
    case Integer.parse(digits) do
      {ts, ""} when ts >= 0 -> {:ok, ts}
      _ -> :error
    end
  end

  defp unix_seconds(_), do: :error

  # With the reason, for the client to offer the owner's vouch
  defp refused(conn, {:witness_not_vouched = reason, message}),
    do: conn |> refuse(403, message, %{reason: reason})

  defp refused(conn, {reason, message}) do
    status =
      case reason do
        :bad_request -> 400
        :unauthorized -> 401
        :not_found -> 404
        :conflict -> 409
      end

    conn |> refuse(status, message)
  end

  defp refuse(conn, status, message, extra \\ %{}) do
    body = %{statusCode: status, error: Status.reason_phrase(status), message: message}

    conn
    |> put_status(status)
    |> json(Map.merge(body, extra))
  end
end
