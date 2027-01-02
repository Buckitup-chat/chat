defmodule Chat.Test.DefaultUnitFixtures do
  @moduledoc """
  A Default unit other than the internal one, for `Chat.Test.PgPairCase` tests.

  Not for async tests: the Default unit is one per VM.
  """

  alias Chat.Repo
  alias Ecto.Adapters.SQL.Sandbox

  @default_key {Chat.Storage.Default, :unit}

  @doc "Setup: checks out the internal unit's repo beside the pair; restores the Default on exit"
  def beside_internal(_context) do
    :ok = Sandbox.checkout(Repo)
    Sandbox.mode(Repo, {:shared, self()})
    default = :persistent_term.get(@default_key, nil)
    ExUnit.Callbacks.on_exit(fn -> :persistent_term.put(@default_key, default) end)
  end

  @doc """
  What `Default.switch_to/1` does that readers of the Default could notice. The rest of it
  (Electric, CubDB) has no counterpart on a test unit.
  """
  def switch_default(unit) do
    :persistent_term.put(@default_key, unit)
    Phoenix.PubSub.broadcast(Chat.PubSub, "storage", {:default_switched, unit})
  end
end
