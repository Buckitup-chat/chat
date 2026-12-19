defmodule Chat.Recovery.Gateway.TunnelsTest do
  @moduledoc "Not async: the registry is one per VM."

  use ExUnit.Case, async: false

  alias Chat.Recovery.Gateway.Tunnels

  setup do
    start_supervised!({Tunnels, max_per_operator: 2, max_total: 3})
    :ok
  end

  test "maps a node id to the socket that claimed it, until the socket dies" do
    socket = socket_claiming("n_a", "u_1")
    assert Tunnels.lookup("n_a") == socket

    stop(socket)
    assert Tunnels.lookup("n_a") == nil
  end

  test "a newer claim replaces the older socket and tells it" do
    older = socket_claiming("n_a", "u_1")

    assert :ok = Tunnels.claim("n_a", "u_1")
    assert Tunnels.lookup("n_a") == self()
    assert_receive {:replaced, ^older}

    # The older one dying does not drop the newer tunnel
    stop(older)
    assert Tunnels.lookup("n_a") == self()
  end

  test "refuses tunnels over the operator's limit and over the total" do
    socket_claiming("n_a", "u_1")
    socket_claiming("n_b", "u_1")
    assert {:error, :limit} = Tunnels.claim("n_c", "u_1")

    socket_claiming("n_c", "u_2")
    assert {:error, :limit} = Tunnels.claim("n_d", "u_3")
    assert Tunnels.lookup("n_d") == nil
  end

  test "a node claiming its own id again does not count twice" do
    socket_claiming("n_a", "u_1")
    socket_claiming("n_b", "u_2")
    socket_claiming("n_c", "u_2")

    assert :ok = Tunnels.claim("n_a", "u_1")
    assert :ok = Tunnels.claim("n_a", "u_1")
  end

  defp socket_claiming(node_id, operator) do
    test = self()

    socket =
      spawn(fn ->
        send(test, {:claimed, self(), Tunnels.claim(node_id, operator)})

        receive do
          :tunnel_replaced -> send(test, {:replaced, self()})
        end

        receive do: (:stop -> :ok)
      end)

    assert_receive {:claimed, ^socket, :ok}
    socket
  end

  defp stop(socket) do
    ref = Process.monitor(socket)
    Process.exit(socket, :kill)
    assert_receive {:DOWN, ^ref, :process, _, _}
    # The registry has seen the death once a call after it returns
    :sys.get_state(Tunnels)
  end
end
