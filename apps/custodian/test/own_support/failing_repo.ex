defmodule Custodian.Test.FailingRepo do
  @moduledoc """
  The test repo, except that the calling process' `fail/2` makes one of its
  functions raise or exit, as on a full disk or a lost connection.
  """

  alias Custodian.Store.Share
  alias Custodian.Test.Repo

  # raises on purpose: the store-down path under test
  @dialyzer {:nowarn_function, fail!: 1}

  @doc """
  Makes `what` fail by `how` while `fun` runs: `:any` call, a `:transaction`,
  an `:insert` of a share or a `:read` of one
  """
  def failing(what, how, fun) do
    Process.put(__MODULE__, {what, how})
    fun.()
  after
    Process.delete(__MODULE__)
  end

  def transaction(fun) do
    check(:transaction)
    Repo.transaction(fun)
  end

  def insert!(%Share{} = share, opts \\ []) do
    check(:insert)
    Repo.insert!(share, opts)
  end

  def one(query) do
    if match?(%{from: %{source: {_, Share}}}, query), do: check(:read), else: check(:any)
    Repo.one(query)
  end

  def query!(sql, params), do: pass(:query!, [sql, params])
  def insert_all(schema, rows, opts), do: pass(:insert_all, [schema, rows, opts])
  def exists?(query), do: pass(:exists?, [query])
  def all(query), do: pass(:all, [query])
  def update_all(query, updates), do: pass(:update_all, [query, updates])
  def aggregate(query, aggregate), do: pass(:aggregate, [query, aggregate])
  def delete_all(query), do: pass(:delete_all, [query])

  defp pass(function, args) do
    check(:any)
    apply(Repo, function, args)
  end

  defp check(what) do
    case Process.get(__MODULE__) do
      {failing, how} when failing in [:any, what] -> fail!(how)
      _ -> :ok
    end
  end

  defp fail!(:raise), do: raise(DBConnection.ConnectionError, "connection lost")
  defp fail!(:exit), do: exit(:noproc)
end
