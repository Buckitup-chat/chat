defmodule Chat.Recovery.Eth.Revert do
  @moduledoc """
  What an `eth_call` the RPC refused means for the recovery contracts.

  `:not_found` only for the contract's `SecretDoesNotExist()`. Any other revert
  (code 3, revert data, or a message that names a revert) is `:bad_answer`, as
  at an address of another contract. Any other error is the RPC node's own, so
  the chain is `:unreachable`.
  """

  alias Chat.Recovery.Eth.Keccak

  @unknown_secret "SecretDoesNotExist()"
                  |> Keccak.hash()
                  |> binary_part(0, 4)
                  |> Base.encode16(case: :lower)
                  |> then(&("0x" <> &1))

  @doc "Classifies the JSON-RPC error `{code, message, data}` of a refused `eth_call`"
  @spec classify(integer(), String.t(), term()) :: :not_found | :bad_answer | :unreachable
  def classify(code, message, data) do
    revert_data = revert_data(data)

    cond do
      revert_data && String.starts_with?(revert_data, @unknown_secret) -> :not_found
      code == 3 or revert_data != nil or message =~ ~r/revert|VM execution error/i -> :bad_answer
      true -> :unreachable
    end
  end

  # Not always the bare hex: some nodes send "Reverted 0x…"
  defp revert_data(data) do
    with true <- is_binary(data),
         [hex] <- Regex.run(~r/0x[0-9a-f]*/i, data),
         true <- byte_size(hex) >= byte_size(@unknown_secret) do
      String.downcase(hex)
    else
      _ -> nil
    end
  end
end
