defmodule Chat.Recovery.Gateway.TunnelsTest do
  @moduledoc "Not async: the registry is one per VM."

  use ExUnit.Case, async: false

  alias Chat.Recovery.Gateway.Tunnels

  @u1 {:operator, "u_1"}
  @u2 {:operator, "u_2"}
  @unproven {:unproven, :all}

  setup do
    start_supervised!({Tunnels, max_per_operator: 2, max_total: 4, max_unproven: 2})
    :ok
  end

  test "maps a node id to the socket that claimed it, until the socket dies" do
    socket = socket_claiming("n_a", @u1)
    assert Tunnels.lookup("n_a") == socket

    stop(socket)
    assert Tunnels.lookup("n_a") == nil
  end

  test "a newer claim replaces the older socket and tells it" do
    older = socket_claiming("n_a", @u1)

    assert :ok = Tunnels.claim("n_a", @u1)
    assert Tunnels.lookup("n_a") == self()
    assert_receive {:replaced, ^older}

    # The older one dying does not drop the newer tunnel
    stop(older)
    assert Tunnels.lookup("n_a") == self()
  end

  test "refuses tunnels over a proven operator's limit and over the total" do
    socket_claiming("n_a", @u1)
    socket_claiming("n_b", @u1)
    assert {:error, :limit} = Tunnels.claim("n_c", @u1)

    socket_claiming("n_c", @u2)
    socket_claiming("n_d", @unproven)
    assert {:error, :limit} = Tunnels.claim("n_e", {:operator, "u_3"})
    assert Tunnels.lookup("n_e") == nil
  end

  test "unproven nodes share one cap, whatever operator they name" do
    socket_claiming("n_a", @unproven)
    socket_claiming("n_b", @unproven)

    assert {:error, :limit} = Tunnels.claim("n_c", @unproven)
    # A proven operator still has its own slots
    assert :ok = Tunnels.claim("n_c", @u1)
  end

  test "unproven nodes take none of a proven operator's slots" do
    socket_claiming("n_a", @unproven)
    socket_claiming("n_b", @unproven)

    socket_claiming("n_c", @u1)
    assert :ok = Tunnels.claim("n_d", @u1)
  end

  test "a node claiming its own id again does not count twice" do
    socket_claiming("n_a", @u1)
    socket_claiming("n_b", @u2)
    socket_claiming("n_c", @u2)

    assert :ok = Tunnels.claim("n_a", @u1)
    assert :ok = Tunnels.claim("n_a", @u1)
  end

  describe "reclaim/2" do
    test "moves the caller's own tunnel to another bucket, under the limits" do
      socket_claiming("n_b", @u2)
      socket_claiming("n_c", @u2)
      assert :ok = Tunnels.claim("n_a", @unproven)

      assert {:error, :limit} = Tunnels.reclaim("n_a", @u2)
      assert :ok = Tunnels.reclaim("n_a", @u1)
      assert Tunnels.lookup("n_a") == self()
    end

    test "a replaced socket cannot take its id back" do
      older = socket_claiming("n_a", @u1)
      assert :ok = Tunnels.claim("n_a", @u1)
      assert_receive {:replaced, ^older}

      send(older, {:reclaim, "n_a", @u1})
      assert_receive {:reclaimed, ^older, {:error, :replaced}}
      assert Tunnels.lookup("n_a") == self()
    end

    test "answers :replaced for an id with no tunnel" do
      assert {:error, :replaced} = Tunnels.reclaim("n_a", @u1)
      assert Tunnels.lookup("n_a") == nil
    end
  end

  defp socket_claiming(node_id, bucket) do
    test = self()

    socket =
      spawn(fn ->
        send(test, {:claimed, self(), Tunnels.claim(node_id, bucket)})

        receive do
          :tunnel_replaced -> send(test, {:replaced, self()})
        end

        receive do
          {:reclaim, id, again} -> send(test, {:reclaimed, self(), Tunnels.reclaim(id, again)})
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
