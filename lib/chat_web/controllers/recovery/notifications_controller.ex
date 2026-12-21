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

  alias Chat.Recovery.Config
  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.TelegramBot
  alias Chat.Recovery.Notifications.TelegramLinks
  alias Chat.Recovery.OwnerProof
  alias Chat.TimeKeeper
  alias Plug.Conn.Status

  @address ~r/\A0x[0-9a-f]{40}\z/i

  @doc "`{wallet, kind, target, ts, sig}` → `201 {id, kind, secret}`; the secret is shown once"
  def subscribe(conn, params) do
    with {:enabled, true} <- {:enabled, Config.enabled?(:notifications)},
         {:kind, "" <> kind} <- {:kind, params["kind"]},
         {:target, "" <> target} when target != "" <- {:target, params["target"]},
         {:ok, wallet} <- prove(params, {:subscribe, kind, target}),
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
    with {:bot, "" <> bot} <- {:bot, TelegramBot.username()},
         {:ok, wallet} <- prove(params, :link),
         {:ok, link} <- TelegramLinks.buy(wallet, ts!(params), bot, TimeKeeper.now_unix()) do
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
         {:ts, {:ok, ts}} <- {:ts, unix_seconds(params["ts"])},
         :ok <- OwnerProof.check(purpose, wallet, ts, sig) do
      {:ok, wallet}
    else
      {:wallet, _} -> {:error, {:bad_request, "wallet is required"}}
      {:address, false} -> {:error, {:bad_request, "wallet must be an Ethereum address"}}
      {:sig, _} -> {:error, {:bad_request, "sig is required"}}
      {:ts, :error} -> {:error, {:unauthorized, "ts must be unix seconds"}}
      {:error, reason} -> {:error, {:unauthorized, reason}}
    end
  end

  defp ts!(params), do: params["ts"] |> unix_seconds() |> then(fn {:ok, ts} -> ts end)

  # A JSON body carries a number, a query a string
  defp unix_seconds(ts) when is_integer(ts) and ts >= 0, do: {:ok, ts}

  defp unix_seconds("" <> digits) do
    case Integer.parse(digits) do
      {ts, ""} when ts >= 0 -> {:ok, ts}
      _ -> :error
    end
  end

  defp unix_seconds(_), do: :error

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

  defp refuse(conn, status, message) do
    conn
    |> put_status(status)
    |> json(%{statusCode: status, error: Status.reason_phrase(status), message: message})
  end
end
