defmodule Chat.Recovery.Notifications.Webhook.Address do
  @moduledoc """
  Which hosts a webhook may reach: public ones only. A server, and a device in
  its owner's home LAN, must not be made to `POST` at its own neighbours.

  A URL is judged twice: by its literal when subscribed (`judge_host/1`), and
  by what the name resolves to at each delivery (`public/2`), since a public
  name may point at a private address, and may change after it was accepted.
  """

  import Bitwise, only: [&&&: 2, >>>: 2]

  alias Chat.Turn.Cidr
  alias Chat.Turn.PeerPolicy

  @type resolver :: (String.t() -> [:inet.ip_address()])

  @multicast_v4 {{224, 0, 0, 0}, 4}

  # IPv4-compatible (loopback `::1` included), NAT64, 6to4 and Teredo carry an
  # IPv4 address, private ranges included
  @private_v6 [
    {{0, 0, 0, 0, 0, 0, 0, 0}, 96},
    {{0xFC00, 0, 0, 0, 0, 0, 0, 0}, 7},
    {{0xFE80, 0, 0, 0, 0, 0, 0, 0}, 10},
    {{0x64, 0xFF9B, 0, 0, 0, 0, 0, 0}, 96},
    {{0x2002, 0, 0, 0, 0, 0, 0, 0}, 16},
    {{0x2001, 0, 0, 0, 0, 0, 0, 0}, 32}
  ]

  @doc "The host of a URL as it is judged and resolved: lowercase, no trailing dot"
  @spec normalize(String.t()) :: String.t()
  def normalize(host), do: host |> String.trim_trailing(".") |> String.downcase()

  @doc "`:ok` when the literal `host` may name a public one, or why not"
  @spec judge_host(String.t()) :: :ok | {:error, String.t()}
  def judge_host(host) do
    case {parse(host), public_name?(host)} do
      {{:ok, address}, _} -> refuse_private(address)
      {{:error, _}, true} -> :ok
      {{:error, _}, false} -> {:error, "url must name a public host"}
    end
  end

  @doc """
  An address of `host` to connect to, by `resolve`. One private address among
  them refuses the host.
  """
  @spec public(String.t(), resolver()) ::
          {:ok, :inet.ip_address()} | {:error, :private_address | :unresolved}
  def public(host, resolve) do
    case resolve.(host) do
      [] ->
        {:error, :unresolved}

      [first | _] = addresses ->
        if Enum.any?(addresses, &private?/1), do: {:error, :private_address}, else: {:ok, first}
    end
  end

  @doc "The addresses of `host`, IPv4 first: a device may have no IPv6 route"
  @spec resolve(String.t()) :: [:inet.ip_address()]
  def resolve(host) do
    name = String.to_charlist(host)

    Enum.flat_map([:inet, :inet6], fn family ->
      case :inet.getaddrs(name, family) do
        {:ok, addresses} -> addresses
        {:error, _} -> []
      end
    end)
  end

  # Not the strict form: `127.1`, `0x7f.1` and `2130706433` connect as well
  defp parse(host), do: host |> String.to_charlist() |> :inet.parse_address()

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
    address
    |> private_ranges()
    |> Enum.any?(&Cidr.contains?(&1, address))
  end

  defp private_ranges(address) when tuple_size(address) == 4,
    do: [@multicast_v4 | PeerPolicy.base_blacklist()]

  defp private_ranges(_address), do: @private_v6
end
