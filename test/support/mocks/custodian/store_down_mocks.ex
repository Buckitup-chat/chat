defmodule ChatSupport.Mocks.Custodian.RaisingStoreMock do
  @moduledoc "Stand-in for `Custodian.Store` whose repo is not started: every call raises"

  def claim_nonce(_nonce, _ts), do: raise("could not lookup Ecto repo")
  def release_nonce(_nonce, _ts), do: :ok
end

defmodule ChatSupport.Mocks.Custodian.ExitingStoreMock do
  @moduledoc "Stand-in for `Custodian.Store` whose calls exit, as a dead repo process does"

  def claim_nonce(_nonce, _ts), do: exit(:noproc)
  def release_nonce(_nonce, _ts), do: :ok
end

defmodule ChatSupport.Mocks.Custodian.RaisingHoldingsMock do
  @moduledoc "Stand-in for `Custodian.Holdings` on a store that raises"

  def held(_secret_id, _rpc_opts), do: raise("could not lookup Ecto repo")
end

defmodule ChatSupport.Mocks.Custodian.ExitingHoldingsMock do
  @moduledoc "Stand-in for `Custodian.Holdings` on a store whose calls exit"

  def held(_secret_id, _rpc_opts), do: exit(:timeout)
end

defmodule ChatSupport.Mocks.Custodian.WriteDownStoreMock do
  @moduledoc """
  Stand-in for `Custodian.Store` in `Custodian.Deposit` whose writes raise, as
  on a full disk; the time window is the real one
  """

  defdelegate check_window(ts), to: Custodian.Store

  def stage(_secret_id, _version, _share_ecies, _depositor), do: raise("disk full")
  def put(_secret_id, _version, _share_ecies, _owner), do: raise("disk full")
end
