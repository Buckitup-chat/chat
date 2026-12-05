defmodule Chat.Firmware.KeyId do
  @moduledoc """
  Firmware key id: first 6 lowercase hex chars of `sha256(raw_key)`.

  The single definition of a key id — safe to log, unlike the key itself.
  """

  @spec of(binary()) :: String.t()
  def of(raw_key) when is_binary(raw_key) do
    raw_key
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 6)
  end
end
