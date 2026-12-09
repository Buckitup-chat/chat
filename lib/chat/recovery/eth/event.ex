defmodule Chat.Recovery.Eth.Event do
  @moduledoc """
  A decoded contract event: its Solidity name, where it was logged, and its
  arguments by snake_case name (values as `Chat.Recovery.Eth.Abi.Codec` gives them).
  """

  @enforce_keys [:name, :args]
  defstruct [:name, :address, :block_number, :log_index, :tx_hash, args: %{}]

  @type t :: %__MODULE__{
          name: String.t(),
          address: String.t() | nil,
          block_number: non_neg_integer() | nil,
          log_index: non_neg_integer() | nil,
          tx_hash: String.t() | nil,
          args: %{atom() => term()}
        }
end
