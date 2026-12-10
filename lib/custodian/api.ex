defmodule Custodian.Api do
  @moduledoc """
  What the node answers. Chat reaches it through `Custodian.call/2` only.

  The process decides whether the node serves. It checks the store's format,
  makes the node key if there is none and then publishes the node's identity.
  Operations run in the caller, so a slow one does not hold the others.

  - A store that does not answer (Postgres down, starting or not migrated yet)
    is asked again with exponential backoff.
  - A store of a format this code cannot use stops the node from serving for
    good. There is no retry: the process stays, so that nothing restarts it.
  - A switch of the Default storage unit brings another store. The node stops
    serving and the check runs again, whatever it said about the old one.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Config
  alias Custodian.Endorsement
  alias Custodian.KeyStore
  alias Custodian.Store

  @storage_topic "storage"

  @defaults [
    retry_after: :timer.seconds(1),
    max_backoff: :timer.minutes(1),
    check_format: &Store.check_format/0
  ]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The serving node's identity, `:error` when no node runs or its store is not checked yet"
  @spec identity() :: {:ok, %{id: String.t()}} | :error
  def identity do
    # Not asked of the process: the check may keep it busy for seconds
    case :ets.whereis(__MODULE__) do
      :undefined -> :error
      table -> table |> :ets.lookup(:identity) |> published()
    end
  rescue
    # The node stopped during the call
    ArgumentError -> :error
  end

  defp published([{:identity, identity}]), do: {:ok, identity}
  defp published([]), do: :error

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
    Phoenix.PubSub.subscribe(Chat.PubSub, @storage_topic)

    state =
      @defaults
      |> Keyword.merge(opts)
      |> Map.new()
      |> Map.merge(%{failures: 0, retry: nil})

    {:ok, state, {:continue, :check}}
  end

  @impl true
  def handle_continue(:check, state), do: check(state)

  @impl true
  def handle_info(message, %{retry: retry} = state) do
    case message do
      {:default_switched, _unit} ->
        :ets.delete(__MODULE__, :identity)
        check(%{state | failures: 0})

      {:check, ^retry} ->
        check(state)

      _ ->
        {:noreply, state}
    end
  end

  # A retry still on its way no longer matches `retry`
  defp check(state) do
    state = %{state | retry: nil}

    case safely(state.check_format) do
      :ok ->
        KeyStore.AdminDb.load_or_create()
        :ets.insert(__MODULE__, {:identity, %{id: KeyStore.AdminDb.id()}})
        {:noreply, %{state | failures: 0}}

      {:error, {:store_format, _} = reason} ->
        ["node stays down, its store is unusable: ", inspect(reason)] |> log(:error)
        {:noreply, state}

      {:error, reason} ->
        back_off(state, reason)
    end
  end

  defp back_off(%{failures: failures} = state, reason) do
    delay = min(state.retry_after * 2 ** min(failures, 10), state.max_backoff)

    ["store check failed, next in ", inspect(delay), " ms: ", inspect(reason)] |> log(:warning)

    retry = make_ref()
    Process.send_after(self(), {:check, retry}, delay)
    {:noreply, %{state | failures: failures + 1, retry: retry}}
  end

  defp safely(fun) do
    fun.()
  rescue
    e -> {:error, Exception.message(e)}
  catch
    :exit, reason -> {:error, reason}
  end
end
