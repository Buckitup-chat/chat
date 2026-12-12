defmodule Chat.Recovery.ConnectivityTest do
  # The switches ask on the shared platform topic
  use ExUnit.Case, async: false

  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Connectivity.Services
  alias Phoenix.PubSub

  @outgoing_topic Application.compile_env!(:chat, :topic_to_platform)

  @online_after 50
  @offline_after 120

  setup do
    name = Module.concat(__MODULE__, "C#{System.unique_integer([:positive])}")
    PubSub.subscribe(Chat.PubSub, Connectivity.topic(name))

    %{name: name}
  end

  describe "on a device" do
    setup %{name: name} do
      start_switch(name, always_online: false)
      register_service(name, :svc)

      :ok
    end

    test "{:internet, true} starts services after the debounce, not before", %{name: name} do
      internet(name, true)

      refute_receive {:started, :svc}, @online_after - 20
      assert_receive {:started, :svc}, 200
      assert_receive {:recovery_connectivity, true}
      assert Connectivity.online?(name)
    end

    test "a flap shorter than the debounce starts or stops nothing", %{name: name} do
      internet(name, true)
      internet(name, false)
      refute_receive {:started, :svc}, @online_after * 2
      refute Connectivity.online?(name)

      go_online!(name)
      pid = running(name, :svc)
      internet(name, false)
      internet(name, true)
      refute_receive {:recovery_connectivity, _}, @offline_after * 2
      assert running(name, :svc) == pid
    end

    test "{:internet, false} stops services after the offline debounce", %{name: name} do
      go_online!(name)
      internet(name, false)

      Process.sleep(@offline_after - 40)
      assert running(name, :svc)
      assert_receive {:recovery_connectivity, false}, 200
      refute running(name, :svc)
      refute Connectivity.online?(name)
    end

    test "a repeated signal does not restart the debounce", %{name: name} do
      internet(name, true)
      Process.sleep(@online_after - 20)
      internet(name, true)

      assert_receive {:started, :svc}, 40
    end

    test "a service runs only while its condition holds", %{name: name} do
      {:ok, flag} = Agent.start_link(fn -> false end)
      register_service(name, :gated, fn -> Agent.get(flag, & &1) end)
      go_online!(name)
      refute running(name, :gated)

      Agent.update(flag, fn _ -> true end)
      reconcile!(name)
      assert_receive {:started, :gated}

      Agent.update(flag, fn _ -> false end)
      reconcile!(name)
      refute running(name, :gated)
    end

    test "a condition that exits or throws doesn't crash the switch", %{name: name} do
      pid = Process.whereis(name)
      register_service(name, :exits, fn -> exit(:noproc) end)
      register_service(name, :throws, fn -> throw(:oops) end)
      go_online!(name)

      assert running(name, :svc)
      refute running(name, :exits)
      refute running(name, :throws)
      assert Process.whereis(name) == pid
    end
  end

  describe "the minute tick" do
    test "restarts a service that died and asks the platform again", %{name: name} do
      PubSub.subscribe(Chat.PubSub, @outgoing_topic)
      start_switch(name, always_online: false, tick_every: 50)
      register_service(name, :svc)
      go_online!(name)
      assert_receive {:started, :svc}
      flush_asks()

      name |> Services.names() |> Map.fetch!(:children) |> stop_children()
      assert_receive {:started, :svc}, 200
      assert_receive :internet_state, 200
    end
  end

  defp stop_children(children) do
    children
    |> DynamicSupervisor.which_children()
    |> Enum.each(fn {_, pid, _, _} -> DynamicSupervisor.terminate_child(children, pid) end)
  end

  describe "static services" do
    @tag :capture_log
    test "are registered at start and again after the whole tree restarts", %{name: name} do
      supervisor = start_switch(name, always_online: true, services: [service(:static)])
      assert_receive {:started, :static}

      ref = Process.monitor(supervisor)
      Process.exit(supervisor, :kill)
      assert_receive {:DOWN, ^ref, _, _, _}

      assert_receive {:started, :static}, 500
    end
  end

  describe "asking the platform" do
    setup do
      PubSub.subscribe(Chat.PubSub, @outgoing_topic)
    end

    test "asks for the current state until it answers", %{name: name} do
      start_switch(name, always_online: false, ask_every: 30)
      assert_receive :internet_state
      assert_receive :internet_state, 100

      internet(name, true)
      Process.sleep(50)
      flush_asks()
      refute_receive :internet_state, 100
    end

    test "a restarted switch asks again and follows the answer", %{name: name} do
      start_switch(name, always_online: false)
      register_service(name, :svc)
      go_online!(name)
      flush_asks()

      ref = name |> Process.whereis() |> Process.monitor()
      name |> Process.whereis() |> Process.exit(:kill)
      assert_receive {:DOWN, ^ref, _, _, _}

      assert_receive :internet_state, 200
      internet(name, true)
      assert_receive {:recovery_connectivity, true}, 200
      assert running(name, :svc)
    end
  end

  describe "on a server" do
    test "is online at boot and starts services on registration", %{name: name} do
      start_switch(name, always_online: true)

      assert_receive {:recovery_connectivity, true}
      assert Connectivity.online?(name)

      register_service(name, :svc)
      assert_receive {:started, :svc}
    end

    test "the application's switch is online on host" do
      assert Connectivity.online?()
    end
  end

  defp start_switch(name, opts) do
    opts = [name: name, online_after: @online_after, offline_after: @offline_after] ++ opts

    {Connectivity.Supervisor, opts}
    |> Supervisor.child_spec(id: name)
    |> start_supervised!()
  end

  defp register_service(name, id, condition \\ fn -> true end) do
    {^id, spec, condition} = service(id, condition)
    Connectivity.register(id, spec, condition, name)
    reconcile!(name)
  end

  defp service(id, condition \\ fn -> true end) do
    test = self()
    start = fn -> send(test, {:started, id}) end
    spec = fn -> %{id: id, start: {Agent, :start_link, [fn -> start.() end]}} end

    {id, spec, condition}
  end

  # `reconcile/1` is a cast: a call after it returns once it is done
  defp reconcile!(name) do
    Connectivity.reconcile(name)
    Connectivity.online?(name)
  end

  defp internet(name, up?), do: send(name, {:platform_response, {:internet, up?}})

  defp go_online!(name) do
    internet(name, true)

    receive do
      {:recovery_connectivity, true} -> :ok
    after
      200 -> raise "switch did not go online"
    end
  end

  defp running(name, id), do: name |> Services.names() |> Services.running(id)

  defp flush_asks do
    receive do
      :internet_state -> flush_asks()
    after
      0 -> :ok
    end
  end
end
