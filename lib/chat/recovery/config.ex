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

  An empty variable counts as unset; a malformed one fails the boot with its
  name. Without `RPC_URL` and both contract addresses every service is off,
  whatever its own switch says.
  """

  @key __MODULE__
  @default_reorg_depth 64
  @gateway_modes %{"off" => :off, "vouched" => :vouched, "open" => :open}
  @booleans %{"true" => true, "false" => false}

  @doc "Puts the per-boot config"
  def setup do
    %{
      chain_id: env_int("CHAIN_ID", nil, 1),
      rpc_url: env("RPC_URL"),
      secret_recovery_address: env("SECRET_RECOVERY_ADDRESS"),
      key_registry_address: env("KEY_REGISTRY_ADDRESS"),
      start_block: env_int("START_BLOCK", nil, 1),
      reorg_depth: env_int("REORG_DEPTH", @default_reorg_depth, 0),
      gateway: env_choice("RECOVERY_GATEWAY", @gateway_modes, :off),
      indexer: env_choice("INDEXER_ENABLED", @booleans, true),
      notifications: env_choice("NOTIFICATIONS_ENABLED", @booleans, true),
      node: env_choice("NODE_ALLOWED", @booleans, true)
    }
    |> then(&:persistent_term.put(@key, &1))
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

  defp configured? do
    [rpc_url(), secret_recovery_address(), key_registry_address()]
    |> Enum.all?()
  end

  def chain_id, do: get(:chain_id)
  def rpc_url, do: get(:rpc_url)
  def secret_recovery_address, do: get(:secret_recovery_address)
  def key_registry_address, do: get(:key_registry_address)
  def start_block, do: get(:start_block)
  def reorg_depth, do: get(:reorg_depth)
  def gateway, do: get(:gateway)

  defp get(key), do: @key |> :persistent_term.get() |> Map.fetch!(key)
end
