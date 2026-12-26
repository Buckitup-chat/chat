defmodule CustodianNode.ApplicationTest do
  @moduledoc "Not async: the environment is one per VM."

  use ExUnit.Case, async: false

  alias CustodianNode.Application, as: NodeApplication

  test "refuses to run with distributed Erlang" do
    assert :ok = NodeApplication.check_not_distributed!(fn -> false end)

    assert_raise RuntimeError, ~r/without distributed Erlang/, fn ->
      NodeApplication.check_not_distributed!(fn -> true end)
    end
  end

  test "does not start without its configuration" do
    chain_id = System.get_env("CHAIN_ID")
    System.delete_env("CHAIN_ID")
    if chain_id, do: on_exit(fn -> System.put_env("CHAIN_ID", chain_id) end)

    assert_raise ArgumentError, "CHAIN_ID must be set", fn ->
      NodeApplication.start(:normal, [])
    end
  end

  test "nothing of chat is among the applications it runs" do
    applications = closure([:custodian_node], MapSet.new())

    assert :custodian in applications
    for app <- [:chat, :phoenix, :phoenix_pubsub, :electric], do: refute(app in applications)
  end

  defp closure([], seen), do: seen

  defp closure([app | rest], seen) do
    if app in seen do
      closure(rest, seen)
    else
      Application.load(app)
      closure((Application.spec(app, :applications) || []) ++ rest, MapSet.put(seen, app))
    end
  end
end
