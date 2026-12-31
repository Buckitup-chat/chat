defmodule Chat.Recovery.Indexer.CaughtUpTest do
  @moduledoc "Not async: `CaughtUp.forget/0` is for every database"

  use ExUnit.Case, async: false

  alias Chat.Recovery.Indexer.CaughtUp

  @repo __MODULE__.DriveRepo

  setup do
    on_exit(&CaughtUp.forget/0)
  end

  test "what one repo process reached does not count for the next under its name" do
    start_repo()
    CaughtUp.mark(@repo)
    assert CaughtUp.recent?(@repo)

    stop_supervised!(@repo)
    refute CaughtUp.recent?(@repo)

    start_repo()
    refute CaughtUp.recent?(@repo)
  end

  # As a drive's repo, started anew when a drive is plugged in
  defp start_repo do
    start_supervised!(%{id: @repo, start: {Agent, :start_link, [fn -> nil end, [name: @repo]]}})
  end
end
