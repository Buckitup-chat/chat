defmodule Custodian.Id do
  @moduledoc """
  The id of a custodian node, derived from its public key: nobody can claim a
  node's id without its key.
  """

  @doc """
  `n_` and the lowercase hex of the first 16 bytes of SHA3-256 of the node's
  public key, in its compressed form.
  """
  @spec from_pubkey(<<_::264>>) :: String.t()
  def from_pubkey(<<prefix, _::binary-size(32)>> = public_key) when prefix in [2, 3] do
    <<id::binary-size(16), _::binary>> = Enigma.Hash.hash(public_key)

    "n_" <> Base.encode16(id, case: :lower)
  end

  @doc """
  Whether `id` has the form `from_pubkey/1` makes

      iex> Custodian.Id.valid?("n_" <> String.duplicate("0a", 16))
      true

      iex> Custodian.Id.valid?("n_00")
      false
  """
  @spec valid?(String.t()) :: boolean()
  def valid?(id), do: id =~ ~r/\An_[0-9a-f]{32}\z/
end
