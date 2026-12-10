defmodule Chat.Recovery.Eth.Abi.Codec do
  @moduledoc """
  Solidity ABI encoding of the value types the recovery contracts read and
  emit: `uintN`, `intN`, `address`, `bool`, `bytesN`, `bytes`, `string` and
  dynamic arrays `T[]`. Tuples are left out: only transactions take them, and
  sending transactions stays with the relayer.

  Values: integers as integers, `bool` as boolean, `string` as a string,
  `address` and `bytes`/`bytesN` as lowercase `"0x"` hex — the form JSON-RPC and
  the TypeScript services carry them in.

  Types are parsed once, from ABI strings, with `parse_type/1`.
  """

  @type abi_type ::
          {:uint, pos_integer()}
          | {:int, pos_integer()}
          | :address
          | :bool
          | {:bytes, 1..32}
          | :bytes
          | :string
          | {:array, abi_type()}

  @doc "Parses an ABI type string such as `uint256` or `bytes32[]`."
  @spec parse_type(String.t()) :: abi_type()
  def parse_type(type) do
    if String.ends_with?(type, "[]"),
      do: {:array, type |> String.slice(0..-3//1) |> parse_type()},
      else: parse_scalar(type)
  end

  defp parse_scalar(type) do
    case type do
      "address" -> :address
      "bool" -> :bool
      "string" -> :string
      "bytes" -> :bytes
      "uint" <> bits -> {:uint, String.to_integer(bits)}
      "int" <> bits -> {:int, String.to_integer(bits)}
      "bytes" <> size -> {:bytes, String.to_integer(size)}
      _ -> raise ArgumentError, "unsupported ABI type #{inspect(type)}"
    end
  end

  @doc "Whether the type is encoded in the tail (behind an offset) rather than in place."
  @spec dynamic?(abi_type()) :: boolean()
  def dynamic?(type), do: type in [:bytes, :string] or match?({:array, _}, type)

  @doc "Decodes `data` as the ABI encoding of a sequence of `types`. Raises on malformed data."
  @spec decode([abi_type()], binary()) :: [term()]
  def decode(types, data) do
    types
    |> Enum.with_index()
    |> Enum.map(fn {type, i} -> decode_at(type, data, i * 32) end)
  end

  @doc "Decodes one 32-byte word as a static `type` (also an indexed event topic)."
  @spec decode_word(abi_type(), <<_::256>>) :: term()
  def decode_word(type, <<word::binary-size(32)>>) do
    case type do
      {:uint, _} -> :binary.decode_unsigned(word)
      {:int, _} -> decode_signed(word)
      :address -> word |> binary_part(12, 20) |> hex()
      :bool -> word |> :binary.decode_unsigned() |> decode_bool()
      {:bytes, size} -> word |> binary_part(0, size) |> hex()
      _dynamic -> hex(word)
    end
  end

  defp decode_signed(<<value::signed-256>>), do: value

  defp decode_bool(0), do: false
  defp decode_bool(1), do: true

  defp decode_at(type, data, head) do
    word = binary_part(data, head, 32)

    if dynamic?(type),
      do: decode_tail(type, data, :binary.decode_unsigned(word)),
      else: decode_word(type, word)
  end

  defp decode_tail(type, data, at) do
    length = data |> binary_part(at, 32) |> :binary.decode_unsigned()
    body = binary_part(data, at + 32, byte_size(data) - at - 32)

    case type do
      :bytes -> body |> binary_part(0, length) |> hex()
      :string -> body |> binary_part(0, length) |> text!()
      {:array, inner} -> inner |> List.duplicate(array_length!(length, body)) |> decode(body)
    end
  end

  # Anyone can put any bytes on chain; JSON takes only UTF-8, and Postgres `text` no NUL either.
  defp text!(string) do
    if String.valid?(string) and not String.contains?(string, <<0>>),
      do: string,
      else: raise(ArgumentError, "string is not storable text")
  end

  # Checked before the list is built: the length is whatever the RPC says, and
  # every element takes at least one 32-byte word.
  defp array_length!(length, body) when length * 32 <= byte_size(body), do: length
  defp array_length!(_, _), do: raise(ArgumentError, "array is longer than its data")

  @doc "ABI-encodes `values` as a sequence of `types`. Raises on an integer its type cannot hold."
  @spec encode([abi_type()], [term()]) :: binary()
  def encode(types, values) do
    pairs = Enum.zip(types, values)
    head_size = 32 * length(pairs)

    {heads, tails} =
      Enum.map_reduce(pairs, <<>>, fn {type, value}, tails ->
        if dynamic?(type),
          do: {<<head_size + byte_size(tails)::256>>, tails <> encode_tail(type, value)},
          else: {encode_word(type, value), tails}
      end)

    IO.iodata_to_binary([heads, tails])
  end

  defp encode_word(type, value) do
    case type do
      {:uint, bits} ->
        <<in_range!(value, 0..(2 ** bits - 1)//1)::256>>

      {:int, bits} ->
        <<in_range!(value, -(2 ** (bits - 1))..(2 ** (bits - 1) - 1)//1)::signed-256>>

      :address ->
        <<0::96, unhex(value)::binary-size(20)>>

      :bool ->
        <<if(value, do: 1, else: 0)::256>>

      {:bytes, size} ->
        value |> unhex() |> then(&<<&1::binary-size(size)>>) |> pad_right()
    end
  end

  defp in_range!(value, range) do
    if value in range,
      do: value,
      else: raise(ArgumentError, "#{inspect(value)} does not fit #{inspect(range)}")
  end

  defp encode_tail(type, value) do
    case type do
      :bytes ->
        value |> unhex() |> length_prefixed()

      :string ->
        length_prefixed(value)

      {:array, inner} ->
        <<length(value)::256>> <> encode(List.duplicate(inner, length(value)), value)
    end
  end

  defp length_prefixed(bytes), do: <<byte_size(bytes)::256>> <> pad_right(bytes)

  defp pad_right(bytes), do: bytes <> <<0::size(rem(32 - rem(byte_size(bytes), 32), 32) * 8)>>

  @doc "Lowercase `0x` hex of a binary."
  @spec hex(binary()) :: String.t()
  def hex(bytes), do: "0x" <> Base.encode16(bytes, case: :lower)

  @doc "Bytes of `0x` hex, either case. Raises on anything else."
  @spec unhex(String.t()) :: binary()
  def unhex("0x" <> hex), do: Base.decode16!(hex, case: :mixed)
end
