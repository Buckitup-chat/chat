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

  defdelegate holding(secret_id), to: Custodian.Store

  def stage(_secret_id, _version, _share_ecies, _depositor, _nonce), do: raise("disk full")
  def put(_secret_id, _version, _share_ecies, _owner, _nonce), do: raise("disk full")
end

defmodule ChatSupport.Mocks.Custodian.ShareInsertFailsUnitMock do
  @moduledoc """
  Stand-in for `Chat.Storage.Unit` in `Custodian.Store`: the internal unit's
  repo loses its connection on the share insert, after the nonce is spent
  """

  alias ChatSupport.Mocks.Custodian.ShareInsertFailsRepo

  defdelegate internal(), to: Chat.Storage.Unit

  def repo(_unit), do: ShareInsertFailsRepo
end

defmodule ChatSupport.Mocks.Custodian.ShareInsertFailsRepo do
  @moduledoc "The internal unit's repo, except that inserting a share raises a connection error"

  alias Chat.Storage.Unit
  alias Custodian.Store.Share

  # raises on purpose: the store-down path under test
  @dialyzer {:nowarn_function, insert!: 1, insert!: 2}

  def insert!(%Share{}, _opts \\ []),
    do: raise(DBConnection.ConnectionError, "connection lost on the share insert")

  def transaction(fun), do: real().transaction(fun)
  def query!(sql, params), do: real().query!(sql, params)
  def insert_all(schema, rows, opts), do: real().insert_all(schema, rows, opts)
  def exists?(query), do: real().exists?(query)
  def aggregate(query, aggregate), do: real().aggregate(query, aggregate)
  def delete_all(query), do: real().delete_all(query)
  def one(query), do: real().one(query)

  defp real, do: Unit.internal() |> Unit.repo()
end
