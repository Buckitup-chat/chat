defmodule Chat.Recovery.Eth.Abi.Definitions do
  @moduledoc """
  Events and read functions of the recovery contracts, read at compile time
  from the ABI JSON vendored in `priv/recovery/abi/` (the v2 contracts, as the
  TypeScript indexer and the OP Mainnet test deployment use them).

  `Abi.Loader` reads the JSON; see it for the shape of the definitions.
  """

  alias Chat.Recovery.Eth.Abi.Loader

  @abi_dir Path.expand("../../../../../priv/recovery/abi", __DIR__)
  @key_registry Path.join(@abi_dir, "BackitupKeyRegistry.json")
  @secret_recovery Path.join(@abi_dir, "BackitupSecretRecovery.json")

  @external_resource @key_registry
  @external_resource @secret_recovery

  @contracts [key_registry: @key_registry, secret_recovery: @secret_recovery]

  @events @contracts |> Loader.events() |> Map.new()
  @topics Map.new(@events, fn {topic, %{name: name}} -> {name, topic} end)
  @functions @contracts |> Loader.functions() |> Map.new()

  @doc "The event whose `topic0` (32-byte binary) this is, or `nil`."
  def event(topic0), do: Map.get(@events, topic0)

  @doc "`topic0` (32-byte binary) of the event named `name`, for `eth_getLogs` filters."
  def topic0(name), do: Map.fetch!(@topics, name)

  @doc "The read function `name` of `contract` taking `arity` arguments. Raises if there is none."
  def function(contract, name, arity), do: Map.fetch!(@functions, {contract, name, arity})
end
