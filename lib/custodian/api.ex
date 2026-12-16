defmodule Custodian.Api do
  @moduledoc """
  What the node answers. Chat reaches it through `Custodian.call/2` only.

  The process decides whether the node serves. It checks the store's format,
  makes the node key if there is none and then publishes the node's identity.
  Operations run in the caller, so a slow one does not hold the others.

  - A store that does not answer (Postgres down, starting or not migrated yet)
    is asked again with exponential backoff.
  - A store of a format this code cannot use stops the node from serving for
    good. There is no retry: the process stays, so that nothing restarts it,
    and `store_unusable?/0` tells why the node is down.

  The store is on the internal unit, so a switch of the Default storage unit
  does not touch a running node.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Config
  alias Custodian.Endorsement
  alias Custodian.KeyStore
  alias Custodian.Store

  @defaults [
    retry_after: :timer.seconds(1),
    max_backoff: :timer.minutes(1),
    check_format: &Store.check_format/0
  ]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The serving node's identity, `:error` when no node runs or its store is not checked yet"
  @spec identity() :: {:ok, %{id: String.t()}} | :error
  def identity, do: published(:identity)

  @doc "Whether the node stays down because its store has a format this code cannot use"
  @spec store_unusable?() :: boolean()
  def store_unusable?, do: published(:store_unusable) == {:ok, true}

  # Not asked of the process: the check may keep it busy for seconds
  defp published(key) do
    with table when table != :undefined <- :ets.whereis(__MODULE__),
         [{^key, value}] <- :ets.lookup(table, key) do
      {:ok, value}
    else
      _ -> :error
    end
  rescue
    # The node stopped during the call
    ArgumentError -> :error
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

  @impl true
  def init(opts) do
    :ets.new(__MODULE__, [:named_table, :protected, read_concurrency: true])

    state =
      @defaults
      |> Keyword.merge(opts)
      |> Map.new()
      |> Map.put(:failures, 0)

    {:ok, state, {:continue, :check}}
  end

  @impl true
  def handle_continue(:check, state), do: check(state)

  @impl true
  def handle_info(:check, state), do: check(state)

  defp check(state) do
    case safely(state.check_format) do
      :ok ->
        KeyStore.AdminDb.load_or_create()
        :ets.insert(__MODULE__, {:identity, %{id: KeyStore.AdminDb.id()}})
        {:noreply, state}

      {:error, {:store_format, _} = reason} ->
        ["node stays down, its store is unusable: ", inspect(reason)] |> log(:error)
        :ets.insert(__MODULE__, {:store_unusable, true})
        {:noreply, state}

      {:error, reason} ->
        back_off(state, reason)
    end
  end

  defp back_off(%{failures: failures} = state, reason) do
    delay = min(state.retry_after * 2 ** min(failures, 10), state.max_backoff)

    ["store check failed, next in ", inspect(delay), " ms: ", inspect(reason)] |> log(:warning)

    Process.send_after(self(), :check, delay)
    {:noreply, %{state | failures: failures + 1}}
  end

  defp safely(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  catch
    :exit, reason -> {:error, reason}
  end
end
