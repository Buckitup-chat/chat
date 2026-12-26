defmodule Custodian.Store.Nonce do
  @moduledoc """
  A nonce of a signed request the custodian node accepted, with that request's
  own `ts` (unix seconds). Local only: in no Electric shape and no sync.
  """

  use Ecto.Schema

  @primary_key false

  schema "recovery_node_nonces" do
    field(:nonce, :string, primary_key: true)
    field(:ts, :integer)
  end
end
