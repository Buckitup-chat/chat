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
  matters; the answer's body is not read.

  `config :chat, #{inspect(__MODULE__)}, req_options: […]` is merged into every
  request (tests stub it through `Req.Test`).
  """

  import Bitwise, only: [&&&: 2, >>>: 2]

  @timeout :timer.seconds(10)

  @private_v4 [
    {{0, 0, 0, 0}, 8},
    {{10, 0, 0, 0}, 8},
    {{100, 64, 0, 0}, 10},
    {{127, 0, 0, 0}, 8},
    {{169, 254, 0, 0}, 16},
    {{172, 16, 0, 0}, 12},
    {{192, 168, 0, 0}, 16},
    {{224, 0, 0, 0}, 3}
  ]

  # NAT64, 6to4 and Teredo carry an IPv4 address, private ranges included
  @private_v6 [
    {{0, 0, 0, 0, 0, 0, 0, 0}, 128},
    {{0, 0, 0, 0, 0, 0, 0, 1}, 128},
    {{0xFC00, 0, 0, 0, 0, 0, 0, 0}, 7},
    {{0xFE80, 0, 0, 0, 0, 0, 0, 0}, 10},
    {{0x64, 0xFF9B, 0, 0, 0, 0, 0, 0}, 96},
    {{0x2002, 0, 0, 0, 0, 0, 0, 0}, 16},
    {{0x2001, 0, 0, 0, 0, 0, 0, 0}, 32}
  ]

  @doc """
  `:ok` when `target` is an `https` URL without credentials naming a public
  host, or the reason it is not. Judges the literal only: a lookup here would
  not bind what the request resolves at delivery.
  """
  @spec validate_target(String.t()) :: :ok | {:error, String.t()}
  def validate_target(target) do
    case URI.new(target) do
      {:ok, %URI{userinfo: userinfo}} when userinfo not in [nil, ""] ->
        {:error, "url must not carry credentials"}

      {:ok, %URI{scheme: "https", host: "" <> host}} when host != "" ->
        host |> String.trim_trailing(".") |> validate_host()

      {:ok, %URI{scheme: "https"}} ->
        {:error, "target must be a URL"}

      {:ok, %URI{scheme: scheme}} when is_binary(scheme) ->
        {:error, "url must be https"}

      _ ->
        {:error, "target must be a URL"}
    end
  end

  defp validate_host(host) do
    case {host |> String.to_charlist() |> :inet.parse_strict_address(), public_name?(host)} do
      {{:ok, address}, _} -> refuse_private(address)
      {{:error, _}, true} -> :ok
      {{:error, _}, false} -> {:error, "url must name a public host"}
    end
  end

  defp public_name?(host),
    do:
      host != "localhost" and not String.ends_with?(host, ".localhost") and
        String.contains?(host, ".")

  defp refuse_private(address) do
    if private?(address),
      do: {:error, "url must not point at a private or local address"},
      else: :ok
  end

  defp private?({0, 0, 0, 0, 0, 0xFFFF, high, low}),
    do: private?({high >>> 8, high &&& 0xFF, low >>> 8, low &&& 0xFF})

  defp private?(address) do
    ranges = if tuple_size(address) == 4, do: @private_v4, else: @private_v6
    Enum.any?(ranges, fn {net, bits} -> in_net?(address, net, bits) end)
  end

  defp in_net?(address, net, bits) do
    size = if tuple_size(address) == 4, do: 8, else: 16
    <<a::bitstring-size(^bits), _::bitstring>> = to_bits(address, size)
    <<n::bitstring-size(^bits), _::bitstring>> = to_bits(net, size)

    a == n
  end

  defp to_bits(address, size),
    do: for(part <- Tuple.to_list(address), into: <<>>, do: <<part::size(size)>>)

  @doc "A new subscription's HMAC key, shown to the subscriber once"
  @spec new_secret() :: String.t()
  def new_secret, do: 32 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

  @doc "The receiver's side of the check: hex HMAC-SHA256 of `body` keyed by `secret`"
  @spec sign(String.t(), iodata()) :: String.t()
  def sign(secret, body),
    do: :hmac |> :crypto.mac(:sha256, secret, body) |> Base.encode16(case: :lower)

  @doc "One attempt to deliver `payload` (a map) to `url`; any 2xx answer delivers"
  @spec deliver(String.t(), map(), String.t(), integer()) :: :ok | {:error, term()}
  def deliver(url, payload, secret, now) do
    body = payload |> Map.put(:ts, now) |> Jason.encode!()

    [
      url: url,
      body: body,
      headers: [
        {"content-type", "application/json"},
        {"x-backitup-timestamp", Integer.to_string(now)},
        {"x-backitup-signature", sign(secret, body)}
      ],
      redirect: false,
      retry: false,
      receive_timeout: @timeout,
      connect_options: [timeout: @timeout]
    ]
    |> Keyword.merge(req_options())
    |> Req.post()
    |> case do
      {:ok, %Req.Response{status: status}} when status in 200..299 -> :ok
      {:ok, %Req.Response{status: status}} -> {:error, {:status, status}}
      {:error, exception} -> {:error, exception}
    end
  end

  defp req_options,
    do: :chat |> Application.get_env(__MODULE__, []) |> Keyword.get(:req_options, [])
end
