defmodule Chat.Recovery.Eth.Abi do
  @moduledoc """
  Reads the recovery contracts: decodes their event logs and encodes/decodes
  the read calls the node and indexer make (`canDecrypt`, `roundState`,
  `getSecret`, …).

  Contracts are `:secret_recovery` (`BackitupSecretRecovery`) and
  `:key_registry` (`BackitupKeyRegistry`).
  """

  alias Chat.Recovery.Eth.Abi.Codec
  alias Chat.Recovery.Eth.Abi.Definitions
  alias Chat.Recovery.Eth.Event

  @round_states [:none, :voting, :time_lock, :window, :expired]

  @doc """
  Decodes a JSON-RPC log (as `eth_getLogs` returns it) into an `Event`.

  `{:error, :unknown_event}` for a log neither contract emits,
  `{:error, :malformed}` for one whose topics or data are missing or do not fit
  its event, or that is not mined yet (no block number).
  """
  @spec decode_log(map()) :: {:ok, Event.t()} | {:error, :unknown_event | :malformed}
  def decode_log(%{"topics" => topics, "data" => data} = log) do
    case lookup_event(topics) do
      nil -> {:error, :unknown_event}
      event -> safely(fn -> build_event(event, tl(topics), data, log) end)
    end
  end

  def decode_log(_), do: {:error, :malformed}

  defp lookup_event(["0x" <> topic0 | _]) do
    case Base.decode16(topic0, case: :mixed) do
      {:ok, topic} -> Definitions.event(topic)
      :error -> nil
    end
  end

  defp lookup_event(_), do: nil

  defp build_event(event, indexed, data, log) do
    {topic_inputs, data_inputs} =
      Enum.split_with(event.inputs, fn {_, _, indexed?} -> indexed? end)

    topic_args = decode_topics(topic_inputs, indexed)

    {keys, types} = data_inputs |> Enum.map(fn {key, type, _} -> {key, type} end) |> Enum.unzip()
    data_args = Enum.zip(keys, Codec.decode(types, Codec.unhex(data)))

    %Event{
      name: event.name,
      address: String.downcase(log["address"]),
      block_number: quantity(log["blockNumber"]),
      log_index: quantity(log["logIndex"]),
      tx_hash: String.downcase(log["transactionHash"]),
      args: Map.new(topic_args ++ data_args)
    }
  end

  defp decode_topics(inputs, topics) when length(inputs) == length(topics) do
    Enum.zip_with(inputs, topics, fn {key, type, _}, topic ->
      {key, Codec.decode_word(type, Codec.unhex(topic))}
    end)
  end

  @doc "`topic0` of the event `name` as `0x` hex, for `eth_getLogs` topic filters."
  @spec event_topic(String.t()) :: String.t()
  def event_topic(name), do: name |> Definitions.topic0() |> Codec.hex()

  @doc "Arguments of the event `name` in ABI order, as `{key, type, indexed?}`."
  @spec event_inputs(String.t()) :: [{atom(), Codec.abi_type(), boolean()}]
  def event_inputs(name),
    do: name |> Definitions.topic0() |> Definitions.event() |> Map.fetch!(:inputs)

  @doc "Calldata (`0x` hex) for the read function `name` of `contract` with `args`."
  @spec encode_call(atom(), String.t(), list()) :: String.t()
  def encode_call(contract, name, args) do
    function = Definitions.function(contract, name, length(args))

    Codec.hex(function.selector <> Codec.encode(function.inputs, args))
  end

  @doc """
  Decodes what `eth_call` returned for `name` of `contract` with `arity` args:
  a single output as its value, several as a map by output name.
  """
  @spec decode_result(atom(), String.t(), non_neg_integer(), String.t()) ::
          {:ok, term()} | {:error, :malformed}
  def decode_result(contract, name, arity, result) do
    %{outputs: outputs} = Definitions.function(contract, name, arity)

    {keys, types} = Enum.unzip(outputs)

    safely(fn ->
      case Codec.decode(types, Codec.unhex(result)) do
        [single] -> single
        values -> keys |> Enum.zip(values) |> Map.new()
      end
    end)
  end

  @doc "The contract's `RoundState` enum member for the `uint8` `roundState` returns."
  @spec round_state(integer()) :: {:ok, atom()} | {:error, :unknown_round_state}
  def round_state(value) when value in 0..4//1, do: {:ok, Enum.at(@round_states, value)}
  def round_state(_), do: {:error, :unknown_round_state}

  defp quantity("0x" <> hex), do: String.to_integer(hex, 16)

  defp safely(fun) do
    {:ok, fun.()}
  rescue
    _ in [ArgumentError, MatchError, CaseClauseError, FunctionClauseError] -> {:error, :malformed}
  end
end
