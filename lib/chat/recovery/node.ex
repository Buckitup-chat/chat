defmodule Chat.Recovery.Node do
  @moduledoc """
  Chat as the host of the custodian node (`pq_recovery_services` § The facade),
  a library of its own (`apps/custodian`).

  `call/2` is the one way from chat to the node: nothing else in chat calls the
  node's modules to serve a request. On a device the node runs in the chat VM
  (`vm`). On a server chat is a `proxy`: the node runs in its own release
  (`apps/custodian_node`), and `call/2` is an HTTP call to its localhost
  listener (`Chat.Recovery.Config.node_mode/0`).

  In the chat VM the node's store stays on the internal unit, whichever unit
  is `Default`. Its key is in AdminDB, a separate database on the same
  internal storage; either can be lost alone, and no share opens without the
  key. No Electric shape, publication or `Chat.Storage.Link` plan carries the
  node's tables, because links copy only the schemas of `Chat.Data.Shapes`.

  The node knows nothing of vouches: chat checks that the owner vouches for the
  KeyWitnessBot, before it runs the node or passes a request on
  (`Chat.Recovery.Node.Witness`).
  """

  alias Chat.DeviceId
  alias Chat.NetworkSynchronization
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Recovery.Config
  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Node.KeyStore
  alias Chat.Recovery.Node.Witness
  alias Chat.Recovery.TunnelClients
  alias Chat.Storage.Unit
  alias Chat.TimeKeeper
  alias Custodian.Endorsement
  alias Custodian.Host
  alias Custodian.NodeUrl
  alias Custodian.Remote

  @doc "Gives the node what it needs of chat. Call it at boot, after `Chat.Recovery.Config.setup/0`."
  @spec setup() :: :ok
  def setup do
    Host.setup(
      repo: fn -> Unit.internal() |> Unit.repo() end,
      key_store: KeyStore,
      deployment: &deployment/0,
      owner: &OwnerBootstrap.owner/0,
      now: &TimeKeeper.now_unix/0,
      online?: &online?/0,
      on_endorsed: &endorsed/0,
      subscribe_migrations: fn -> Phoenix.PubSub.subscribe(Chat.PubSub, "storage") end
    )
  end

  @doc """
  Runs `op` on the node, see `Custodian.call/2`, unless the owner's vouch for the
  KeyWitnessBot is missing (`:witness_not_vouched`, `Witness.guard/3`).

  A draft also gets what chat knows: `url_candidates`, the URLs to offer the
  owner, from chat's endpoint and peers, and `device_id` and `key_witness_bot`,
  whom the owner vouches for and on which device. The bot is named only once its
  card is stored, which the vouches refer to: `:store_unavailable` until then.
  """
  @spec call(Custodian.op(), map()) :: Custodian.result() | Witness.missing()
  def call(op, args \\ %{}) do
    mode = Config.node_mode()

    with {:ok, draft} when op == :draft <-
           Witness.guard(op, mode, fn -> run(mode, op, args) end),
         :ok <- store_witness_card() do
      {:ok,
       Map.merge(draft, %{
         url_candidates: draft |> node_id() |> url_candidates(),
         device_id: DeviceId.id(),
         key_witness_bot: KeyWitnessBot.public()
       })}
    end
  end

  defp store_witness_card do
    with {:error, _reason} <- KeyWitnessBot.Card.store(),
         do: {:error, :not_running, :store_unavailable}
  end

  defp run(:vm, op, args), do: Custodian.call(op, args)
  defp run(:proxy, op, args), do: Remote.call(Config.node_url(), op, proxied(op, args))

  # The node in its own process cannot read its owner's card: chat posts the
  # owner's key, in place of any the client posted
  defp proxied(:endorse, args) do
    sign_pkey =
      with %{sign_pkey: sign_pkey} <- OwnerBootstrap.owner(), do: Base.encode64(sign_pkey)

    Map.put(args, "owner_sign_pkey", sign_pkey)
  end

  defp proxied(_op, args), do: args

  # A remote answer has string keys
  defp node_id(%{id: id}), do: id
  defp node_id(%{"id" => id}), do: id

  defp url_candidates(node_id),
    do: NodeUrl.candidates(own_base(), NetworkSynchronization.list_electric_peers(), node_id)

  # A device serves under a name that is not public
  if Mix.target() == :host do
    defp own_base, do: ChatWeb.Endpoint.url()
  else
    defp own_base, do: nil
  end

  @doc """
  What the connectivity switch runs for the node: the node itself, the tunnels
  to its gateways, and the watcher of the vouch both need (`watcher_opts` go to
  it). As `proxy` none, whatever endorsement AdminDB still has: the node is
  another process', and a server needs no tunnel.
  """
  def services(watcher_opts \\ []) do
    case Config.node_mode() do
      :vm -> [witness_service(watcher_opts), service(), TunnelClients.service(&may_run?/0)]
      :proxy -> []
    end
  end

  @doc """
  The node as a service of the connectivity switch, which starts and stops it:
  an entry of `Chat.Recovery.Connectivity.Supervisor`'s `services:`. It runs
  while the device is online, an endorsement is in force and the owner vouches
  for the KeyWitnessBot: from boot on a server, with the internet on a device.
  """
  def service, do: {:node, fn -> {Custodian.Runner, []} end, &may_run?/0}

  # The last known vouch: the switch must not wait for the database
  defp may_run?, do: Witness.known() == :vouched and Endorsement.in_force?()

  # Offline too: a vouch revoked over LAN must be known before the node starts again
  defp witness_service(opts) do
    {:node_witness, fn -> {Witness.Watcher, opts} end, fn -> Config.enabled?(:node) end,
     :even_offline}
  end

  @doc "Whether the device is online. While the switch is down or restarting, no service runs."
  @spec online?() :: boolean()
  def online? do
    Connectivity.online?()
  catch
    :exit, _ -> false
  end

  # Starts the node, and the tunnels for its URLs. One endorsed offline starts once online.
  defp endorsed do
    Connectivity.reconcile()
    TunnelClients.refresh()
  end

  defp deployment do
    if Config.enabled?(:node) and Config.chain_id() != nil do
      %{
        chain_id: Config.chain_id(),
        rpc_url: Config.rpc_url(),
        contract: Config.secret_recovery_address(),
        rpc_opts: :chat |> Application.get_env(__MODULE__, []) |> Keyword.get(:rpc_opts, [])
      }
    end
  end
end
