defmodule Custodian.NodeUrl do
  @moduledoc """
  The base URLs a node may be endorsed with (`pq_recovery_node_gateway` § The
  descriptor names several URLs): its own, `https://<host>/recovery/node`, or a
  gateway's, `https://<host>/recovery/via/<node id>`.

  Clients hash and fetch the string as it is, so only its canonical form passes:
  what a WHATWG parser would write back unchanged. Bare IPs and `.local` names
  are refused, since clients never offer a node that has one.
  """

  # The last label starts with a letter: WHATWG reads a numeric one as an IPv4 address
  @base ~r/\Ahttps:\/\/(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+(?<tld>[a-z](?:[a-z0-9-]*[a-z0-9])?)(?::(?<port>[1-9][0-9]{0,4}))?(?<path>(?:\/[A-Za-z0-9._~-]+)*)\z/

  @doc "Whether the node `node_id` may be reached at `url`"
  @spec check(String.t(), String.t()) :: :ok | {:error, :invalid_url | :foreign_gateway}
  def check(url, node_id) do
    with %{"tld" => tld, "port" => port, "path" => path} when tld != "local" <-
           Regex.named_captures(@base, url),
         true <- canonical_port?(port),
         segments = String.split(path, "/", trim: true),
         false <- Enum.any?(segments, &(&1 in [".", ".."])) do
      check_route(segments, node_id)
    else
      _ -> {:error, :invalid_url}
    end
  end

  @doc """
  Whether `url`, one `check/2` passed, reaches the node through a gateway

      iex> Custodian.NodeUrl.gateway?("https://gw.example/recovery/via/n1")
      true
      iex> Custodian.NodeUrl.gateway?("https://node.example/recovery/node")
      false
  """
  @spec gateway?(String.t()) :: boolean()
  def gateway?(url) do
    segments =
      url |> URI.parse() |> Map.get(:path) |> to_string() |> String.split("/", trim: true)

    match?(["recovery", "via", _id], Enum.take(segments, -3))
  end

  # 443 is the default one: a canonical URL leaves it out
  defp canonical_port?(""), do: true
  defp canonical_port?(port), do: port != "443" and String.to_integer(port) <= 65_535

  # A gateway serves `/recovery/via/<node id>` and nothing further down, so the
  # pair may stand only right before the final id
  defp check_route(segments, node_id) do
    case {Enum.take(segments, -3), count_via(segments)} do
      {["recovery", "via", ^node_id], 1} -> :ok
      {["recovery", "via", _another], 1} -> {:error, :foreign_gateway}
      {[_, "recovery", "node"], 0} -> :ok
      {["recovery", "node"], 0} -> :ok
      _ -> {:error, :invalid_url}
    end
  end

  defp count_via(segments) do
    segments
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.count(&(&1 == ["recovery", "via"]))
  end

  @doc """
  The URLs to offer the owner: the node's own under `own_base`, if it has one,
  and those through gateways at the `gateway_bases`. A base that yields no
  acceptable URL is left out.
  """
  @spec candidates(String.t() | nil, [String.t()], String.t()) :: [String.t()]
  def candidates(own_base, gateway_bases, node_id) do
    direct = for base <- List.wrap(own_base), do: origin(base) <> "/recovery/node"
    gateways = for base <- gateway_bases, do: origin(base) <> "/recovery/via/" <> node_id

    (direct ++ Enum.sort(gateways))
    |> Enum.uniq()
    |> Enum.filter(&(check(&1, node_id) == :ok))
  end

  # `URI.to_string/1` leaves out the scheme's default port, peers' URLs carry it
  defp origin(base) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(base)

    %URI{scheme: scheme, host: host && String.downcase(host), port: port} |> URI.to_string()
  end
end
