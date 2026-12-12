defmodule Custodian.Supervisor do
  @moduledoc """
  The tree of a node in the chat VM. While it runs, `Custodian.call/2` serves.

  Not in the application tree: whoever knows that the owner endorsed the node
  and the device is online starts and stops it. Stopping it leaves the shares
  and the key where they are.

  `Custodian.Store` has no process here: it works through `Chat.Repo`.
  """

  use Supervisor

  alias Custodian.Api
  alias Custodian.KeyStore
  alias Custodian.Store

  @doc """
  Starts the node, with a new key if it has none. Refuses with
  `{:error, {:store_format, _}}` a store this code cannot use.
  """
  def start_link(opts \\ []) do
    with :ok <- Store.check_format(),
         :ok <- KeyStore.AdminDb.load_or_create() do
      Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
    end
  end

  @impl true
  def init(_opts), do: Supervisor.init([Api], strategy: :one_for_one)
end
