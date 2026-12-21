defmodule Chat.Recovery.Config do
  @moduledoc """
  Deployment configuration of the recovery services (`pq_recovery_services`),
  read from env once at boot.

  | Variable | Default |
  |---|---|
  | `CHAIN_ID`, `RPC_URL`, `SECRET_RECOVERY_ADDRESS`, `KEY_REGISTRY_ADDRESS`, `START_BLOCK` | none |
  | `REORG_DEPTH` | `64` |
  | `RECOVERY_GATEWAY` (`off`, `vouched`, `open`) | `off` |
  | `INDEXER_ENABLED`, `NOTIFICATIONS_ENABLED`, `NODE_ALLOWED` | `true` |
  | `TM_TOKEN` (this server's Telegram bot) | none: no Telegram channel |
  | `RECOVERY_NODE_MODE` (`vm`, `proxy`, `process`) | `vm` |
  | `RECOVERY_NODE_URL` (`proxy`: the node's localhost listener) | `http://127.0.0.1:4401` |
  | `RECOVERY_NODE_PORT` (`process`: the port it listens on) | `4401` |
  | `RECOVERY_NODE_DIR` (`process`: its key store) | none, required in `process` |
  | `RECOVERY_NODE_OWNER` (`process`: the `user_hash` whose endorsement it takes) | none, required in `process` |

  The node mode (`pq_recovery_services` § Two ways to run): `vm` runs the node
  in the chat VM; on a server chat runs as `proxy`, calling the node over HTTP,
  and the node's own release as `process`.

  An empty variable counts as unset; a malformed one fails the boot with its
  name. `RPC_URL` takes an `http`, `https`, `ws` or `wss` URL with a host, the
  addresses `0x` and 40 hex digits (no checksum check). Without `RPC_URL` and
  both contract addresses every service is off, whatever its own switch says;
  with them, `CHAIN_ID` is required.
  """

  alias Chat.Data.Types.UserHash

  @key __MODULE__
  @default_reorg_depth 64
  @gateway_modes %{"off" => :off, "vouched" => :vouched, "open" => :open}
  @node_modes %{"vm" => :vm, "proxy" => :proxy, "process" => :process}
  @default_node_port 4401
  @booleans %{"true" => true, "false" => false}
  @address ~r/^0x[0-9a-fA-F]{40}$/
  @rpc_schemes ~W(http https ws wss)
  @address_hint "0x and 40 hex digits"
  @chain_keys [:rpc_url, :secret_recovery_address, :key_registry_address]

  @doc "Puts the per-boot config"
  def setup do
    %{
      chain_id: env_int("CHAIN_ID", nil, 1),
      rpc_url: env_valid("RPC_URL", &rpc_url?/1, "an http, https, ws or wss URL with a host"),
      secret_recovery_address: env_valid("SECRET_RECOVERY_ADDRESS", &address?/1, @address_hint),
      key_registry_address: env_valid("KEY_REGISTRY_ADDRESS", &address?/1, @address_hint),
      start_block: env_int("START_BLOCK", nil, 1),
      reorg_depth: env_int("REORG_DEPTH", @default_reorg_depth, 0),
      gateway: env_choice("RECOVERY_GATEWAY", @gateway_modes, :off),
      indexer: env_choice("INDEXER_ENABLED", @booleans, true),
      notifications: env_choice("NOTIFICATIONS_ENABLED", @booleans, true),
      node: env_choice("NODE_ALLOWED", @booleans, true),
      telegram_token: env("TM_TOKEN"),
      node_mode: env_choice("RECOVERY_NODE_MODE", @node_modes, :vm),
      node_url:
        env_valid("RECOVERY_NODE_URL", &http_url?/1, "an http URL with a host") ||
          "http://127.0.0.1:#{@default_node_port}",
      node_port: env_int("RECOVERY_NODE_PORT", @default_node_port, 1),
      node_dir: env("RECOVERY_NODE_DIR"),
      node_owner:
        env_valid("RECOVERY_NODE_OWNER", &user_hash?/1, "u_ and 128 lowercase hex digits")
    }
    |> tap(&require_chain_id/1)
    |> tap(&require_in_process(&1, :node_dir, "RECOVERY_NODE_DIR"))
    |> tap(&require_in_process(&1, :node_owner, "RECOVERY_NODE_OWNER"))
    |> then(&:persistent_term.put(@key, &1))
  end

  defp require_chain_id(%{chain_id: chain_id} = config) do
    if is_nil(chain_id) and chain_set?(config) do
      raise ArgumentError, "CHAIN_ID must be set when RPC_URL and both contract addresses are"
    end
  end

  defp require_in_process(%{node_mode: mode} = config, key, name) do
    if mode == :process and is_nil(config[key]) do
      raise ArgumentError, "#{name} must be set when RECOVERY_NODE_MODE is process"
    end
  end

  defp env(name) do
    case System.get_env(name, "") |> String.trim() do
      "" -> nil
      value -> value
    end
  end

  defp env_int(name, default, min) do
    with value when is_binary(value) <- env(name),
         {number, ""} when number >= min <- Integer.parse(value) do
      number
    else
      nil -> default
      _ -> raise ArgumentError, "#{name} must be an integer of at least #{min}"
    end
  end

  defp env_valid(name, valid?, hint) do
    value = env(name)

    if is_nil(value) or valid?.(value),
      do: value,
      else: raise(ArgumentError, "#{name} must be #{hint}")
  end

  defp address?(value), do: value =~ @address

  defp rpc_url?(value) do
    case URI.parse(value) do
      %URI{scheme: scheme, host: host} when scheme in @rpc_schemes -> host not in [nil, ""]
      _ -> false
    end
  end

  defp http_url?(value) do
    case URI.parse(value) do
      %URI{scheme: "http", host: host} -> host not in [nil, ""]
      _ -> false
    end
  end

  defp user_hash?(value), do: UserHash.cast(value) == {:ok, value}

  defp env_choice(name, choices, default) do
    with value when is_binary(value) <- env(name),
         :error <- Map.fetch(choices, value) do
      raise ArgumentError, "#{name} must be one of: #{choices |> Map.keys() |> Enum.join(", ")}"
    else
      nil -> default
      {:ok, choice} -> choice
    end
  end

  @doc """
  Whether the configuration lets a service run. A node also needs its owner's
  endorsement, which is not checked here.
  """
  def enabled?(service) do
    case service do
      :gateway -> configured?() and gateway() != :off
      _ when service in [:indexer, :notifications, :node] -> configured?() and get(service)
    end
  end

  defp configured?, do: @key |> :persistent_term.get() |> chain_set?()

  defp chain_set?(config), do: config |> Map.take(@chain_keys) |> Map.values() |> Enum.all?()

  def chain_id, do: get(:chain_id)
  def rpc_url, do: get(:rpc_url)
  def secret_recovery_address, do: get(:secret_recovery_address)
  def key_registry_address, do: get(:key_registry_address)
  def start_block, do: get(:start_block)
  def reorg_depth, do: get(:reorg_depth)
  def gateway, do: get(:gateway)
  def telegram_token, do: get(:telegram_token)
  def node_mode, do: get(:node_mode)
  def node_url, do: get(:node_url)
  def node_port, do: get(:node_port)
  def node_dir, do: get(:node_dir)
  def node_owner, do: get(:node_owner)

  defp get(key), do: @key |> :persistent_term.get() |> Map.fetch!(key)
end
