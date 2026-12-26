defmodule Custodian.Test.TestHost do
  @moduledoc """
  A host that may run a node, on the test repo and a key store in memory. The
  host is one per VM: not for async tests.
  """

  import Custodian.Test.NodeFixtures, only: [create_account: 0]

  alias Custodian.Host
  alias Custodian.Test.FailingRepo
  alias Custodian.Test.MemoryKeyStore

  @deployment %{
    chain_id: 11_155_111,
    rpc_url: "https://rpc.example",
    contract: "0x45907bD5636CCECE1819fCd6433DEC71C78F3BB3"
  }

  @doc "A new host: no key, endorsement or owner, and the system's clock"
  def start_host do
    ExUnit.Callbacks.start_supervised!(MemoryKeyStore)

    put_options(
      repo: fn -> FailingRepo end,
      key_store: MemoryKeyStore,
      deployment: fn -> @deployment end,
      owner_key: fn _ -> nil end
    )
  end

  @doc "Changes the host's options, see `Custodian.Host`"
  def configure_host(changes),
    do: __MODULE__ |> :persistent_term.get() |> Keyword.merge(changes) |> put_options()

  defp put_options(opts) do
    :persistent_term.put(__MODULE__, opts)
    Host.setup(opts)
  end

  @doc "Another deployment, or `nil` for a host that may not run a node"
  def deploy(changes) do
    deployment = changes && Map.merge(@deployment, changes)
    configure_host(deployment: fn -> deployment end)
  end

  @doc "An account that owns the host"
  def create_owner do
    %{user_hash: user_hash, sign_pkey: sign_pkey} = owner = create_account()
    configure_host(owner_key: fn asked -> if asked == user_hash, do: sign_pkey end)

    owner
  end

  @doc "Sets the host's clock to `unix` seconds"
  def set_time(unix) do
    offset = unix - System.monotonic_time(:second)
    configure_host(now: fn -> System.monotonic_time(:second) + offset end)
  end
end
