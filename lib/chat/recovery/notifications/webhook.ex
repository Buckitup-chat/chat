defmodule Chat.Recovery.Notifications.Webhook do
  @moduledoc """
  A signed JSON `POST` to a URL the owner registered: the webhook contract of
  the TypeScript backend (`README.md`, "The webhook contract"), so a receiver
  written for either server works with both.

      Content-Type: application/json
      X-Backitup-Timestamp: <unix seconds>
      X-Backitup-Signature: <hex HMAC-SHA256 of the raw body, keyed by the subscription secret>

  `ts` is inside the signed body as well. A redirect is not followed: it would
  bounce the request at a host `validate_target/1` refused. Only the status
  matters; the answer's body is not read. Delivery is at least once: a receiver
  drops repeats by the body's `eventId`.

  The host is resolved at each delivery, and the request goes to the very
  address found public (`Chat.Recovery.Notifications.Webhook.Address`).

  `config :chat, #{inspect(__MODULE__)}` takes `resolve:` and `post:` in place
  of `Address.resolve/1` and `Connection.post/5`, for tests.
  """

  alias Chat.Recovery.Notifications.Webhook.Address
  alias Chat.Recovery.Notifications.Webhook.Connection

  @timeout :timer.seconds(5)

  @doc """
  `:ok` when `target` is an `https` URL without credentials naming a public
  host, or the reason it is not. Judges the literal only: what a name resolves
  to is judged at each delivery.
  """
  @spec validate_target(String.t()) :: :ok | {:error, String.t()}
  def validate_target(target) do
    case URI.new(target) do
      {:ok, %URI{userinfo: userinfo}} when userinfo not in [nil, ""] ->
        {:error, "url must not carry credentials"}

      {:ok, %URI{scheme: "https", host: "" <> host}} when host != "" ->
        host |> Address.normalize() |> Address.judge_host()

      {:ok, %URI{scheme: "https"}} ->
        {:error, "target must be a URL"}

      {:ok, %URI{scheme: scheme}} when is_binary(scheme) ->
        {:error, "url must be https"}

      _ ->
        {:error, "target must be a URL"}
    end
  end

  @doc "A new subscription's HMAC key, shown to the subscriber once"
  @spec new_secret() :: String.t()
  def new_secret, do: 32 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

  @doc "The receiver's side of the check: hex HMAC-SHA256 of `body` keyed by `secret`"
  @spec sign(String.t(), iodata()) :: String.t()
  def sign(secret, body),
    do: :hmac |> :crypto.mac(:sha256, secret, body) |> Base.encode16(case: :lower)

  @doc "The longest `deliver/4` takes once the name is resolved, in ms"
  @spec timeout() :: pos_integer()
  def timeout, do: @timeout

  @doc "One attempt to deliver `payload` (a map) to `url`; any 2xx answer delivers"
  @spec deliver(String.t(), map(), String.t(), integer()) :: :ok | {:error, term()}
  def deliver(url, payload, secret, now) do
    body = payload |> Map.put(:ts, now) |> Jason.encode!()
    uri = url |> URI.parse() |> Map.update!(:host, &Address.normalize/1)

    headers = [
      {"content-type", "application/json"},
      {"x-backitup-timestamp", Integer.to_string(now)},
      {"x-backitup-signature", sign(secret, body)}
    ]

    with {:ok, address} <- Address.public(uri.host, setting(:resolve, &Address.resolve/1)),
         {:ok, status} when status not in 200..299 <-
           setting(:post, &Connection.post/5).(address, uri, headers, body, timeout: @timeout) do
      {:error, {:status, status}}
    else
      {:ok, _delivered} -> :ok
      error -> error
    end
  end

  defp setting(key, default),
    do: :chat |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
end
