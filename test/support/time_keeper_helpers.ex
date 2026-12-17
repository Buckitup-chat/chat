defmodule Chat.Test.TimeKeeperHelpers do
  @moduledoc """
  Moves `Chat.TimeKeeper`'s clock in tests. The offset is global: tests that
  use it are not async, and restore it with `keep_time/1` as a `setup`.
  """

  alias Chat.TimeKeeper

  @doc "A `setup` that puts the clock back after the test"
  def keep_time(_context) do
    saved = TimeKeeper.monotonic_offset()
    ExUnit.Callbacks.on_exit(fn -> set_offset(saved) end)
  end

  @doc "Sets the clock to `unix` seconds"
  def set_time(unix), do: unix |> TimeKeeper.monotonic_offset() |> set_offset()

  defp set_offset(offset), do: :persistent_term.put({TimeKeeper, :offset}, offset)
end
