defmodule CustodianNode.SupervisorTest do
  @moduledoc """
  The node's release as chat's proxy meets it: over HTTP, from no endorsement
  to a released share. Not async: the node is one per VM.
  """

  use CustodianNode.Test.DataCase, async: false

  import Custodian.Test.DepositFixtures, only: [deposit_request: 2, stub_secret: 1]
  import Custodian.Test.NodeFixtures
  import Custodian.Test.ReleaseFixtures

  alias Custodian.KeyStore.CubDb
  alias Custodian.Listener
  alias Custodian.Remote
  alias Custodian.Runner
  alias Custodian.Test.Chain

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    # The listener's processes read the chain stub too
    Req.Test.set_req_test_to_shared()
    on_exit(&Req.Test.set_req_test_to_private/0)

    owner = create_account()

    config = %{
      deployment: %{
        chain_id: 11_155_111,
        rpc_url: "https://rpc.example",
        contract: "0x45907bD5636CCECE1819fCd6433DEC71C78F3BB3",
        rpc_opts: Chain.rpc_opts()
      },
      owner: owner.user_hash,
      dir: Path.join(dir, "node"),
      port: 0
    }

    start_supervised!({CustodianNode.Supervisor, config})

    %{owner: owner, config: config}
  end

  test "waits for the owner's endorsement, then takes deposits and releases them", ctx do
    assert {:ok, %{"reason" => "not_endorsed"}} = call(:info)
    assert Process.whereis(Runner) == nil

    assert {:ok, %{"status" => "endorsed"}} = endorse(ctx.owner)
    await_node()
    assert {:ok, %{"operator_sig" => "" <> _}} = call(:info)

    owner = wallet()
    id = secret_id()
    stub_secret(owner: owner)
    assert {:ok, %{"staged" => false}} = call(:deposit, deposit_request(owner, id))
    assert {:ok, %{"version" => 1}} = call(:holding, %{"id" => id})

    stub_contract(can_decrypt: true)
    assert {:ok, %{"share_ecies" => share}} = call(:release, release_request(owner, id))
    assert {:ok, "the-share"} == open_release(share, owner)
  end

  test "a stranger's endorsement starts nothing" do
    assert {:error, :refused, :not_owner} = endorse(create_account())
    assert Process.whereis(Runner) == nil
  end

  test "an endorsed node keeps running over a newer endorsement, and runs from boot", ctx do
    {:ok, _} = endorse(ctx.owner)
    runner = Process.whereis(Runner)
    {:ok, _} = endorse(ctx.owner, %{issued_at: 1_791_200_001})
    assert runner == Process.whereis(Runner)
    id = CubDb.id()

    stop_supervised!(CustodianNode.Supervisor)
    start_supervised!({CustodianNode.Supervisor, ctx.config})
    await_node()
    assert {:ok, %{"nodeId" => ^id}} = call(:health)
  end

  test "another owner named in the config stops it from serving until that one endorses", ctx do
    {:ok, _} = endorse(ctx.owner)
    next = create_account()

    stop_supervised!(CustodianNode.Supervisor)
    start_supervised!({CustodianNode.Supervisor, %{ctx.config | owner: next.user_hash}})
    assert {:error, :not_running, :not_endorsed} == call(:health)

    assert {:ok, _} = endorse(next, %{issued_at: 1_791_200_001})
    await_node()
    assert {:ok, _} = call(:health)
  end

  # Helpers

  defp call(op, args \\ %{}), do: Remote.call("http://127.0.0.1:#{Listener.port()}", op, args)

  # As chat's proxy posts it, with the key of the owner
  defp endorse(account, posted \\ %{}) do
    {:ok, draft} = call(:draft)
    draft = %{id: draft["id"], chain: draft["chain"], contract: draft["contract"]}

    call(
      :endorse,
      account
      |> endorsement(draft, posted)
      |> Map.put("owner_sign_pkey", Base.encode64(account.sign_pkey))
    )
  end
end
