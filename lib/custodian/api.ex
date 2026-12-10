defmodule Custodian.Api do
  @moduledoc """
  What the node answers. Chat reaches it through `Custodian.call/2` only.

  The process holds the node's identity, derived from its key once at start,
  and by living says that the node runs. Operations run in the caller, so a
  slow one does not hold the others.
  """

  use Agent

  alias Chat.Recovery.Config
  alias Custodian.Endorsement
  alias Custodian.KeyStore
  alias Custodian.Store

  def start_link(_opts) do
    Agent.start_link(fn -> %{id: KeyStore.AdminDb.id()} end, name: __MODULE__)
  end

  @doc "The running node's identity, `:error` when no node runs"
  @spec identity() :: {:ok, %{id: String.t()}} | :error
  def identity do
    {:ok, Agent.get(__MODULE__, & &1)}
  catch
    # Not started, or stopped during the call
    :exit, _ -> :error
  end

  @doc "Runs one operation of the node"
  def handle(op, _args, identity) do
    case op do
      :health ->
        {:ok,
         %{
           nodeId: identity.id,
           contract: Config.secret_recovery_address(),
           secrets: Store.holdings_count()
         }}

      :info ->
        Endorsement.descriptor()

      _ when op in [:deposit, :release, :holding] ->
        {:error, :not_implemented}
    end
  end
end
