defmodule Chat.Test.RecoveryNodeFixtures do
  @moduledoc """
  A host that may run a custodian node, its owner, and the endorsements the
  owner's client would post.

  The node, its key and the owner are one per VM: not for async tests.
  """

  alias Chat.AdminDb
  alias Chat.Data.User
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Recovery.Config
  alias Chat.Recovery.Connectivity
  alias Custodian.Test.Chain
  alias Custodian.Test.NodeFixtures

  @admin_keys [:pq_admin, :recovery_node_key, :recovery_node_endorsement]

  @doc "Configures a deployment and starts from no key, endorsement or owner. Undone on exit."
  def allow_node(_context \\ %{}) do
    config = :persistent_term.get(Config)
    owner = AdminDb.get(:pq_admin)
    forget_node()
    configure_node()

    ExUnit.Callbacks.on_exit(fn ->
      forget_node()
      if owner, do: AdminDb.put(:pq_admin, owner)
      :persistent_term.put(Config, config)
      # A cast: the call after it returns once the node is stopped
      Connectivity.reconcile()
      Connectivity.online?()
    end)
  end

  def configure_node(changes \\ %{}) do
    Config
    |> :persistent_term.get()
    |> Map.merge(%{
      chain_id: 11_155_111,
      rpc_url: "https://rpc.example",
      secret_recovery_address: "0x45907bD5636CCECE1819fCd6433DEC71C78F3BB3",
      key_registry_address: "0x8364c4550CA2171A9bB2277B74C8B73ae2eBF21c",
      node: true
    })
    |> Map.merge(changes)
    |> then(&:persistent_term.put(Config, &1))
  end

  defp forget_node, do: Enum.each(@admin_keys, &CubDB.delete(AdminDb.db(), &1))

  def create_account(name \\ "Owner") do
    identity = User.generate_pq_identity(name)

    Map.merge(identity, %{user_hash: User.extract_pq_card(identity).user_hash})
  end

  @doc "An account that owns this device"
  def create_owner do
    owner = create_account()
    CubDB.delete(AdminDb.db(), :pq_admin)
    :registered = OwnerBootstrap.maybe_register_owner(owner.user_hash, owner.sign_pkey)

    owner
  end

  defdelegate endorsement(account, draft, posted \\ %{}, signed \\ %{}), to: NodeFixtures
  defdelegate await_node(), to: NodeFixtures
  defdelegate set_store_format(format), to: NodeFixtures
  defdelegate fresh_nonce(), to: NodeFixtures

  @doc "The node's chain reads go to the stub of `Custodian.Test.Chain`. Undone on exit."
  def stub_node_chain(_context \\ %{}) do
    Application.put_env(:chat, Chat.Recovery.Node, rpc_opts: Chain.rpc_opts())
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:chat, Chat.Recovery.Node) end)
  end
end
