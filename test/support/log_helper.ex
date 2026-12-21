defmodule Support.LogHelper do
  @moduledoc """
  Captures logs below the test environment's level (`:warning`).

  The level is one per VM: use it only in tests that are not async.
  """

  import ExUnit.CaptureLog, only: [capture_log: 2]

  @doc "The log of `fun`, down to `:debug`."
  def with_debug_log(fun) do
    level = Logger.level()
    Logger.configure(level: :debug)

    try do
      capture_log([level: :debug], fun)
    after
      Logger.configure(level: level)
    end
  end
end
