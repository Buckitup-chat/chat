defmodule Chat.Recovery.ReadApi.View do
  @moduledoc """
  The read API's JSON bodies, with the TypeScript indexer's field names and
  forms: amounts and times as decimal strings, addresses of a projection in
  lowercase but those of a raw event in checksum form.

  Left out is what MongoDB adds to its documents there: `_id`, `__v`,
  `createdAt`, `updatedAt`.
  """

  alias Chat.Recovery.Eth.Abi
  alias Chat.Recovery.Eth.Address
  alias Chat.Recovery.Indexer.IndexedEvent
  alias Chat.Recovery.ReadApi.Secret

  @round_states %{
    none: "None",
    voting: "Voting",
    time_lock: "TimeLock",
    window: "Window",
    expired: "Expired"
  }

  @spec secret(Secret.t(), pos_integer(), integer()) :: map()
  def secret(secret, chain_id, now) do
    %{
      chainId: chain_id,
      id: secret.id,
      owner: secret.owner,
      label: secret.label,
      threshold: secret.threshold,
      recoveryDelay: to_string(secret.recovery_delay),
      recoveryWindow: to_string(secret.recovery_window),
      version: secret.version,
      revoked: secret.revoked,
      recoveryActive: secret.active,
      recoveryRound: secret.round,
      recoveryRecipient: secret.recipient,
      executeAfter: to_string(secret.execute_after),
      expiresAt: to_string(secret.expires_at),
      roundState: round_state(secret, now)
    }
  end

  @spec round_state(Secret.t(), integer()) :: String.t()
  def round_state(secret, now), do: Map.fetch!(@round_states, Secret.round_state(secret, now))

  @doc "A `GuardianShareSet` event as a guardian's share record"
  @spec guardian(IndexedEvent.t()) :: map()
  def guardian(%{args: args} = event) do
    %{
      chainId: event.chain_id,
      id: args["id"],
      version: args["version"],
      stealthAddress: args["stealth_address"],
      shareHash: args["share_hash"]
    }
  end

  @doc "A `StealthMetaAddressSet` event as a wallet's meta-address"
  @spec meta_address(IndexedEvent.t()) :: map()
  def meta_address(%{args: args} = event) do
    %{
      chainId: event.chain_id,
      wallet: args["registrant"],
      scheme: to_string(args["scheme"]),
      stealthMetaAddress: args["stealth_meta_address"]
    }
  end

  @doc "Raw events. An address is checksummed once for all of them: that costs a Keccak hash."
  @spec events([IndexedEvent.t()]) :: [map()]
  def events(events) do
    {views, _checksums} = Enum.map_reduce(events, %{}, &event/2)
    views
  end

  defp event(event, checksums) do
    # By the ABI type: a label may well look like an address
    {args, checksums} =
      event.name
      |> Abi.event_inputs()
      |> Enum.map_reduce(checksums, fn {key, type, _indexed?}, checksums ->
        {value, checksums} = event.args |> Map.fetch!(to_string(key)) |> argument(type, checksums)
        {{camel_case(key), value}, checksums}
      end)

    view = %{
      chainId: event.chain_id,
      address: event.address,
      name: event.name,
      blockNumber: event.block_number,
      logIndex: event.log_index,
      txHash: event.tx_hash,
      blockTimestamp: event.block_timestamp,
      args: Map.new(args)
    }

    {view, checksums}
  end

  defp argument(value, type, checksums) do
    case type do
      {int, _bits} when int in [:uint, :int] ->
        {to_string(value), checksums}

      :address ->
        checksums = Map.put_new_lazy(checksums, value, fn -> Address.checksum(value) end)
        {checksums[value], checksums}

      _ ->
        {value, checksums}
    end
  end

  defp camel_case(key) do
    {first, rest} = key |> to_string() |> Macro.camelize() |> String.split_at(1)
    String.downcase(first) <> rest
  end
end
