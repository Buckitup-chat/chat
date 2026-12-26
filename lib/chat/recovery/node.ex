defmodule Chat.Recovery.Node do
  @moduledoc """
  Chat as the host of the custodian node (`pq_recovery_services` § The facade),
  a library of its own (`apps/custodian`).

  `call/2` is the one way from chat to the node: nothing else in chat calls the
  node's modules to serve a request. Here the node runs in the chat VM.

  The node's store stays on the internal unit, whichever unit is `Default`. Its
  key is in AdminDB, a separate database on the same internal storage; either
  can be lost alone, and no share opens without the key. No Electric shape,
  publication or `Chat.Storage.Link` plan carries the node's tables, because
  links copy only the schemas of `Chat.Data.Shapes`.
  """

  alias Chat.NetworkSynchronization
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Recovery.Config
  alias Chat.Recovery.Connectivity
  alias Chat.Recovery.Node.KeyStore
  alias Chat.Recovery.TunnelClients
  alias Chat.Storage.Unit
  alias Chat.TimeKeeper
  alias Custodian.Endorsement
  alias Custodian.Host
  alias Custodian.NodeUrl

  @doc "Gives the node what it needs of chat. Call it at boot, after `Chat.Recovery.Config.setup/0`."
  @spec setup() :: :ok
  def setup do
    Host.setup(
      repo: fn -> Unit.internal() |> Unit.repo() end,
      key_store: KeyStore,
      deployment: &deployment/0,
      owner_key: &owner_key/1,
      now: &TimeKeeper.now_unix/0,
      online?: &online?/0,
      on_endorsed: &endorsed/0,
      subscribe_migrations: fn -> Phoenix.PubSub.subscribe(Chat.PubSub, "storage") end
    )
  end

  @doc """
  Runs `op` on the node, see `Custodian.call/2`. A draft also gets
  `url_candidates`, the URLs to offer the owner: they come from chat's endpoint
  and peers.
  """
  @spec call(Custodian.op(), map()) :: Custodian.result()
  def call(op, args \\ %{}) do
    with {:ok, draft} when op == :draft <- Custodian.call(op, args),
         do: {:ok, Map.put(draft, :url_candidates, url_candidates(draft.id))}
  end

  defp url_candidates(node_id),
    do: NodeUrl.candidates(own_base(), NetworkSynchronization.list_electric_peers(), node_id)

  # A device serves under a name that is not public
  if Mix.target() == :host do
    defp own_base, do: ChatWeb.Endpoint.url()
  else
    defp own_base, do: nil
  end

  @doc """
  The node as a service of the connectivity switch, which starts and stops it:
  an entry of `Chat.Recovery.Connectivity.Supervisor`'s `services:`. It runs
  while the device is online and an endorsement is in force: from boot on a
  server, with the internet on a device.
  """
  def service, do: {:node, fn -> {Custodian.Runner, []} end, &Endorsement.in_force?/0}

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

  # The user hash is the hash of the card's `sign_pkey`, so the owner's record has the card's key
  defp owner_key(user_hash) do
    case OwnerBootstrap.owner() do
      %{user_hash: ^user_hash, sign_pkey: sign_pkey} -> sign_pkey
      _ -> nil
    end
  end
end
