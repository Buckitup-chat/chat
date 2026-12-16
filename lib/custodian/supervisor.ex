defmodule Custodian.Supervisor do
  @moduledoc """
  The tree of a node in the chat VM. `Custodian.call/2` serves once
  `Custodian.Api` has checked the store.

  Not in the application tree: whoever knows that the owner endorsed the node
  and the device is online starts and stops it. Stopping it leaves the shares
  and the key where they are.

  `Custodian.Store` has no process here: it works through the internal
  unit's repo.
  """

  use Supervisor

  alias Custodian.Api

  @doc "Starts the node. It needs no database to start: `Custodian.Api` waits for it."
  def start_link(opts \\ []), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts), do: Supervisor.init([{Api, opts}], strategy: :one_for_one)
end
