defmodule Chat.Firmware.Keys do
  @moduledoc """
  Firmware encryption keys, read from `:chat, :firmware_keys_raw` at runtime.

  The raw value is a comma-separated list of 64-char hex keys (32 bytes each).
  Keys are append-only: old ones stay to decrypt old releases.

  Keys are never logged or put into error messages — only their ids and entry positions.
  """

  alias Chat.Firmware.KeyId

  @spec all() :: [binary()]
  def all, do: :chat |> Application.get_env(:firmware_keys_raw) |> parse!()

  @spec ids() :: [String.t()]
  def ids, do: all() |> Enum.map(&key_id/1)

  @spec known?(String.t()) :: boolean()
  def known?(id), do: id in ids()

  @spec key_id(binary()) :: String.t()
  def key_id(raw_key), do: KeyId.of(raw_key)

  @doc "Raises `ArgumentError` on malformed config or duplicate key ids. Called at app start."
  @spec validate!() :: :ok
  def validate! do
    ids()
    |> Enum.with_index(1)
    |> Enum.group_by(fn {id, _} -> id end, fn {_, position} -> position end)
    |> Enum.find(&match?({_id, [_, _ | _]}, &1))
    |> case do
      nil ->
        :ok

      {id, positions} ->
        raise ArgumentError,
              "firmware keys: duplicate key id #{id} at entries #{Enum.join(positions, ", ")}"
    end
  end

  @doc "Empty entries (blank value, trailing or doubled commas) are skipped: no keys = no encryption."
  @spec parse!(String.t() | nil) :: [binary()]
  def parse!(raw) when is_binary(raw) do
    raw
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.with_index(1)
    |> Enum.reject(&match?({"", _}, &1))
    |> Enum.map(&decode_entry!/1)
  end

  def parse!(nil), do: []

  def parse!(_raw),
    do: raise(ArgumentError, "firmware keys: config must be a comma-separated string of hex keys")

  defp decode_entry!({hex, position}) do
    case Base.decode16(hex, case: :mixed) do
      {:ok, <<_::binary-size(32)>> = key} -> key
      _ -> raise ArgumentError, "firmware keys: entry #{position} is not a 64-char hex key"
    end
  end
end
