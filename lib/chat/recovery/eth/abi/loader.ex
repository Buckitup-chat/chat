defmodule Chat.Recovery.Eth.Abi.Loader do
  @moduledoc """
  Reads vendored ABI JSON into the event and read-function definitions
  `Abi.Definitions` compiles into function clauses.

  Argument names become snake_case atoms (`recoveryDelay` → `:recovery_delay`).
  Only `view`/`pure` functions are kept: sending transactions is the relayer's.

  Raises on definitions that would shadow one another: two events with one
  `topic0` or one name but different inputs, or two read functions of a
  contract with one name and arity (a same-arity overload).
  """

  alias Chat.Recovery.Eth.Abi.Codec
  alias Chat.Recovery.Eth.Keccak

  @type contracts :: [{contract :: atom(), path :: Path.t()}]

  @doc """
  `{topic0, %{name: name, inputs: [{key, type, indexed?}]}}` for every event of
  `contracts`. An event several contracts share (same signature and inputs) is
  listed once.
  """
  @spec events(contracts()) :: [{binary(), map()}]
  def events(contracts) do
    contracts
    |> entries("event")
    |> Enum.map(fn {_contract, event} -> {topic0(event), event_definition(event)} end)
    |> Enum.uniq()
    |> tap(&ensure_unique!(&1, fn {topic, _} -> topic end, "event topic0"))
    |> tap(&ensure_unique!(&1, fn {_, %{name: name}} -> name end, "event name"))
  end

  @doc """
  `{{contract, name, arity}, %{selector: selector, inputs: types, outputs: [{key, type}]}}`
  for every `view`/`pure` function of `contracts`.
  """
  @spec functions(contracts()) :: [{{atom(), String.t(), non_neg_integer()}, map()}]
  def functions(contracts) do
    for {contract, function} <- entries(contracts, "function"),
        function["stateMutability"] in ["view", "pure"] do
      {{contract, function["name"], length(function["inputs"])}, function_definition(function)}
    end
    |> tap(&ensure_unique!(&1, fn {key, _} -> key end, "read function"))
  end

  defp entries(contracts, type) do
    for {contract, path} <- contracts,
        %{"type" => ^type} = entry <- path |> File.read!() |> Jason.decode!(),
        do: {contract, entry}
  end

  defp event_definition(event) do
    inputs =
      Enum.map(event["inputs"], fn input ->
        {key(input["name"]), Codec.parse_type(input["type"]), input["indexed"]}
      end)

    %{name: event["name"], inputs: inputs}
  end

  defp function_definition(function) do
    %{
      selector: function |> signature() |> Keccak.hash() |> binary_part(0, 4),
      inputs: Enum.map(function["inputs"], &Codec.parse_type(&1["type"])),
      outputs: Enum.map(function["outputs"], &{key(&1["name"]), Codec.parse_type(&1["type"])})
    }
  end

  defp topic0(event), do: event |> signature() |> Keccak.hash()

  defp signature(%{"name" => name, "inputs" => inputs}),
    do: "#{name}(#{Enum.map_join(inputs, ",", & &1["type"])})"

  defp key(""), do: nil

  # compile time, from the vendored ABI only
  # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
  defp key(name), do: name |> Macro.underscore() |> String.to_atom()

  defp ensure_unique!(definitions, key_fun, what) do
    definitions
    |> Enum.frequencies_by(key_fun)
    |> Enum.filter(fn {_key, count} -> count > 1 end)
    |> case do
      [] ->
        :ok

      duplicates ->
        raise ArgumentError,
              "ambiguous #{what}: #{inspect(Enum.map(duplicates, fn {key, _count} -> key end))}"
    end
  end
end
