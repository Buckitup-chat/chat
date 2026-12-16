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
  alias Chat.Repo
  alias Chat.Storage.Unit
  alias Custodian.Api
  alias Custodian.Descriptor
  alias Custodian.Runner
  alias Phoenix.PubSub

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

  @doc "Returns once the node, if one was started, has checked its store"
  def await_node do
    # Each answers after the start, or the check, that it has queued
    for name <- [Runner, Api], pid = Process.whereis(name), do: :sys.get_state(pid)
  end

  @doc "Marks the store as written by a node of another version"
  def set_store_format(format),
    do: Repo.query!("UPDATE recovery_node_meta SET store_format = $1", [format])

  @doc "Tells the node that the Default unit switched, and returns once it has checked the store"
  def switch_default do
    PubSub.broadcast(Chat.PubSub, "storage", {:default_switched, Unit.internal()})
    await_node()
  end

  def create_account(name \\ "Owner") do
    identity = User.generate_pq_identity(name)

    Map.put(identity, :user_hash, User.extract_pq_card(identity).user_hash)
  end

  @doc "An account that owns this device"
  def create_owner do
    owner = create_account()
    CubDB.delete(AdminDb.db(), :pq_admin)
    :registered = OwnerBootstrap.maybe_register_owner(owner.user_hash, owner.sign_pkey)

    owner
  end

  @doc "The body `account`'s client posts after it got `draft`. `signed` replaces what it signs."
  def endorsement(account, draft, posted \\ %{}, signed \\ %{}) do
    fields =
      %{
        id: draft.id,
        chain: draft.chain,
        contract: draft.contract,
        operator: account.user_hash,
        urls: ["https://node.example/recovery/node"],
        issued_at: 1_791_200_000
      }
      |> Map.merge(posted)

    signature =
      fields
      |> Map.merge(signed)
      |> Descriptor.signed_bytes()
      |> EnigmaPq.sign(account.sign_skey)

    %{
      "operator" => fields.operator,
      "urls" => fields.urls,
      "issued_at" => fields.issued_at,
      "operator_sig" => Base.encode64(signature)
    }
  end
end
