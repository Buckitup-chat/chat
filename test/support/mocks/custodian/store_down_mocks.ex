defmodule ChatSupport.Mocks.Custodian.RaisingStoreMock do
  @moduledoc "Stand-in for `Custodian.Store` whose repo is not started: every call raises"

  def claim_nonce(_nonce, _ts), do: raise("could not lookup Ecto repo")
  def release_nonce(_nonce, _ts), do: :ok
end

defmodule ChatSupport.Mocks.Custodian.RaisingHoldingsMock do
  @moduledoc "Stand-in for `Custodian.Holdings` on a store that raises"

  def held(_secret_id, _rpc_opts), do: raise("could not lookup Ecto repo")
end
