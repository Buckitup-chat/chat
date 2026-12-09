defmodule Chat.Recovery.Eth.Abi.Definitions do
  @moduledoc """
  Events and read functions of the recovery contracts, compiled into function
  clauses from the ABI JSON vendored in `priv/recovery/abi/` (the v2 contracts,
  as the TypeScript indexer and the OP Mainnet test deployment use them).

  `Abi.Loader` reads the JSON; see it for the shape of the definitions.
  """

  alias Chat.Recovery.Eth.Abi.Loader

  abi_dir = Path.expand("../../../../../priv/recovery/abi", __DIR__)

  contracts = [
    key_registry: Path.join(abi_dir, "BackitupKeyRegistry.json"),
    secret_recovery: Path.join(abi_dir, "BackitupSecretRecovery.json")
  ]

  for {_contract, path} <- contracts, do: @external_resource(path)

  events = Loader.events(contracts)
  functions = Loader.functions(contracts)

  @doc "The event whose `topic0` (32-byte binary) this is, or `nil`."
  for {topic, event} <- events do
    def event(unquote(topic)), do: unquote(Macro.escape(event))
  end

  def event(_topic0), do: nil

  @doc "`topic0` (32-byte binary) of the event named `name`, for `eth_getLogs` filters."
  for {topic, %{name: name}} <- events do
    def topic0(unquote(name)), do: unquote(topic)
  end

  def topic0(name), do: raise(ArgumentError, "unknown event #{inspect(name)}")

  @doc "The read function `name` of `contract` taking `arity` arguments. Raises if there is none."
  for {{contract, name, arity}, function} <- functions do
    def function(unquote(contract), unquote(name), unquote(arity)),
      do: unquote(Macro.escape(function))
  end

  def function(contract, name, arity),
    do: raise(ArgumentError, "unknown function #{contract}.#{name}/#{arity}")
end
