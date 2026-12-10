defmodule Custodian.RunnerTest do
  @moduledoc "Not async: the runner is one per VM."

  use ExUnit.Case, async: false

  alias Custodian.Runner

  test "retries until the node starts, whatever way the start fails" do
    test = self()
    {:ok, attempts} = Agent.start_link(fn -> 0 end)

    start_runner(fn ->
      case Agent.get_and_update(attempts, &{&1, &1 + 1}) do
        0 -> raise "could not lookup Ecto repo"
        1 -> exit({:noproc, {GenServer, :call, []}})
        2 -> {:error, {:store_format, nil}}
        _ -> start_tree(test)
      end
    end)

    assert_receive {:node, node}, 500
    assert Process.alive?(node)
    assert 4 == Agent.get(attempts, & &1)
  end

  test "starts the node again after its tree died" do
    test = self()
    start_runner(fn -> start_tree(test) end)
    assert_receive {:node, first}, 500

    Process.exit(first, :kill)

    assert_receive {:node, second}, 500
    assert Process.alive?(second)
  end

  test "takes the node down with it" do
    test = self()
    runner = start_runner(fn -> start_tree(test) end)
    assert_receive {:node, node}, 500

    :ok = stop_supervised(Runner)

    refute Process.alive?(runner)
    refute Process.alive?(node)
  end

  # Helpers

  defp start_runner(start_node) do
    start_supervised!({Runner, start_node: start_node, retry_after: 5})
  end

  defp start_tree(test) do
    {:ok, pid} = Supervisor.start_link([], strategy: :one_for_one)
    send(test, {:node, pid})

    {:ok, pid}
  end
end
