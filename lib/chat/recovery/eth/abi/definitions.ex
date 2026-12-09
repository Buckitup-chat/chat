defmodule Chat.Recovery.Eth.Abi.Definitions do
  @moduledoc """
  Events and read functions of the recovery contracts, built at compile time
  from the ABI JSON vendored in `priv/recovery/abi/` (the v2 contracts, as the
  TypeScript indexer and the OP Mainnet test deployment use them).

  Argument names become snake_case atoms (`recoveryDelay` → `:recovery_delay`).
  Only `view`/`pure` functions are kept: sending transactions is the relayer's.
  """

  alias Chat.Recovery.Eth.Abi.Codec
  alias Chat.Recovery.Eth.Keccak

  @contracts %{
    key_registry: "BackitupKeyRegistry.json",
    secret_recovery: "BackitupSecretRecovery.json"
  }

  @abi_dir Path.expand("../../../../../priv/recovery/abi", __DIR__)

  for {_contract, file} <- @contracts, do: @external_resource(Path.join(@abi_dir, file))

  abi_of = fn file -> @abi_dir |> Path.join(file) |> File.read!() |> Jason.decode!() end

  key = fn
    "" -> nil
    # compile time, from the vendored ABI only
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    name -> name |> Macro.underscore() |> String.to_atom()
  end

  signature = fn %{"name" => name, "inputs" => inputs} ->
    "#{name}(#{Enum.map_join(inputs, ",", & &1["type"])})"
  end

  entries = for {contract, file} <- @contracts, entry <- abi_of.(file), do: {contract, entry}

  @events (for {_contract, %{"type" => "event"} = event} <- entries, into: %{} do
             inputs =
               Enum.map(event["inputs"], fn input ->
                 {key.(input["name"]), Codec.parse_type(input["type"]), input["indexed"]}
               end)

             {Keccak.hash(signature.(event)), %{name: event["name"], inputs: inputs}}
           end)

  @functions (for {contract, %{"type" => "function", "stateMutability" => mutability} = function} <-
                    entries,
                  mutability in ["view", "pure"],
                  into: %{} do
                selector = function |> signature.() |> Keccak.hash() |> binary_part(0, 4)
                inputs = Enum.map(function["inputs"], &Codec.parse_type(&1["type"]))

                outputs =
                  Enum.map(function["outputs"], &{key.(&1["name"]), Codec.parse_type(&1["type"])})

                {{contract, function["name"], length(inputs)},
                 %{selector: selector, inputs: inputs, outputs: outputs}}
              end)

  @doc "The event whose `topic0` (32-byte binary) this is, or `nil`."
  def event(topic0), do: Map.get(@events, topic0)

  @doc "`topic0` (32-byte binary) of the event named `name`, for `eth_getLogs` filters."
  def topic0(name) do
    Enum.find_value(@events, fn {topic, event} -> if event.name == name, do: topic end) ||
      raise ArgumentError, "unknown event #{inspect(name)}"
  end

  @doc "The read function `name` of `contract` taking `arity` arguments. Raises if there is none."
  def function(contract, name, arity) do
    Map.get(@functions, {contract, name, arity}) ||
      raise ArgumentError, "unknown function #{contract}.#{name}/#{arity}"
  end
end
