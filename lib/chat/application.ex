defmodule Chat.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  require Logger

  alias Chat.AdminDb.AdminLogger
  alias Chat.Firmware
  alias Chat.Firmware.Keys
  alias Chat.NetworkSynchronization
  alias Chat.NetworkSynchronization.Retrieval
  alias Chat.Recovery.Config, as: RecoveryConfig
  alias Chat.Recovery.Gateway, as: RecoveryGateway
  alias Chat.Recovery.Indexer, as: RecoveryIndexer
  alias Chat.Recovery.Notifications.Delivery.Sender, as: RecoverySender
  alias Chat.Recovery.Notifications.Telegram.Bot, as: RecoveryTelegramBot
  alias Chat.Recovery.TunnelClients, as: RecoveryTunnels
  alias Chat.Turn.Config, as: TurnConfig

  @impl true
  def start(_type, _args) do
    Logger.put_application_level(:ssl, :error)
    log_version()
    RecoveryConfig.setup()

    # The custodian node's own release runs the node and nothing of chat
    case RecoveryConfig.node_mode() do
      :process -> Custodian.OwnProcess.start_link()
      _ -> start_chat()
    end
  end

  defp start_chat do
    Keys.validate!()
    Firmware.sweep()
    TurnConfig.setup()

    children =
      [
        # Start the Telemetry supervisor
        ChatWeb.Telemetry,
        # Start the PubSub system
        {Phoenix.PubSub, name: Chat.PubSub},
        {Registry, name: Chat.Data.File.ChunkPipelineRegistry, keys: :unique},
        Chat.Storage.Units,
        Chat.Storage.Links,
        Chat.Firmware.DownloadTokens,
        Chat.TimeKeeper |> if_on_host(),
        {DynamicSupervisor, name: Chat.RepoDynamicSupervisor, strategy: :one_for_one},
        # Start DB
        Chat.Ordering.Counters,
        Chat.Db.Supervisor,
        Chat.AdminDb,
        Chat.Pq.ServerIdentity,
        # Application Services
        Chat.Challenge,
        Chat.Pq.ReadSession,
        Chat.NetworkSynchronization.Electric.ReadSessions,
        Chat.KeyRingTokens,
        Chat.Broker,
        Chat.ChunkedFilesBroker,
        Chat.User.UsersBroker,
        Chat.Rooms.RoomsBroker,
        Chat.RoomMessageLinksBroker,
        Chat.Sync.CargoRoom,
        Chat.Sync.OnlinersSync,
        Chat.Sync.UsbDriveDumpRoom,
        {DynamicSupervisor, name: Chat.Upload.UploadSupervisor},
        {DynamicSupervisor, name: Chat.Db.FreeSpacesSupervisor},
        ChatWeb.Presence,
        ChatWeb.RateLimiter,
        Chat.Turn.RateLimiter,
        Chat.Turn.AllocationTracker,
        # Recovery services follow the internet (always online on host)
        {Chat.Recovery.Connectivity.Supervisor, services: recovery_services()},
        # Start the Endpoint (http/https)
        {ChatWeb.Endpoint, phoenix_sync: Phoenix.Sync.plug_opts()},
        # Device relay listeners are driven by platform via Chat.Turn.LanRelay
        Chat.Turn.Supervisor |> if_on_host(),
        # Staged boot: Repo → Electric check → ChunkPipeline (host only)
        Chat.DbBootSupervisor |> if_on_host(),
        NetworkSynchronization.Supervisor,
        # Supervised tasks caller
        {Task.Supervisor, name: Chat.TaskSupervisor},
        {Task, &post_start/0}
        # Start a worker by calling: Chat.Worker.start_link(arg)
        # {Chat.Worker, arg}
      ]
      |> Enum.reject(&is_nil/1)

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Chat.Supervisor]

    Supervisor.start_link(children ++ more_children(), opts)
  end

  # coveralls-ignore-start
  if Application.compile_env(:chat, :env) == :test do
    defp more_children, do: []
  else
    defp more_children do
      [
        Chat.ReviewBot.Supervisor,
        Chat.Data.File.GC,
        Chat.Upload.StaleUploadsPruner,
        Chat.Data.ReviewCandidateCleaner
      ]
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ChatWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  @doc "The recovery services of this host: as `proxy`, chat leaves the node to its own process"
  def recovery_services do
    [
      RecoveryIndexer.service(),
      RecoveryGateway.service(),
      RecoveryTelegramBot.service()
    ] ++ RecoverySender.services() ++ node_services(RecoveryConfig.node_mode())
  end

  defp node_services(:proxy), do: []
  defp node_services(_vm), do: [Custodian.Runner.service(), RecoveryTunnels.service()]

  if Mix.target() == :host do
    defp if_on_host(x), do: x
    defp maybe_init_electric_peers, do: NetworkSynchronization.init_electric_peers()
  else
    defp if_on_host(_), do: nil
    defp maybe_init_electric_peers, do: :ok
  end

  # coveralls-ignore-end

  defp post_start do
    {:ok, _pid} = AdminLogger |> LoggerBackends.add()

    Task.Supervisor.start_child(
      Chat.TaskSupervisor,
      &cleanup_old_admin_generations/0,
      shutdown: :brutal_kill
    )

    Task.Supervisor.start_child(
      Chat.TaskSupervisor,
      &init_network/0,
      shutdown: :brutal_kill
    )
  end

  defp cleanup_old_admin_generations do
    log_version()
    Process.sleep(:timer.minutes(5))

    AdminLogger.get_current_generation()
    |> AdminLogger.remove_old_generations()
  end

  defp init_network do
    Retrieval.load_all_chat_modules()
    NetworkSynchronization.init_workers()
    maybe_init_electric_peers()
  end

  defp log_version do
    Logger.info(["[chat] ", get_version()])
  end

  defp get_version do
    cond do
      version = System.get_env("RELEASE_SYS_CONFIG") ->
        version
        |> String.split("/", trim: true)
        |> Enum.at(3)

      version = System.get_env("CHAT_GIT_COMMIT") ->
        version

      true ->
        "version should be here"
    end
  end
end
