defmodule CustodianTest do
  use Custodian.Test.DataCase, async: false

  import Custodian.Test.NodeFixtures, only: [endorsement: 2]

  @ops [:health, :info, :deposit, :release, :holding]

  test "with no node running every operation says it is not endorsed" do
    for op <- @ops -- [:info] do
      assert {:error, :not_running, :not_endorsed} = Custodian.call(op)
    end

    assert {:ok, %{reason: :not_endorsed, operator_sig: nil}} = Custodian.call(:info)
  end

  test "where a node is not allowed every operation says so" do
    deploy(nil)

    for op <- [:draft, :endorse | @ops] do
      assert {:error, :not_running, :disabled} = Custodian.call(op)
    end
  end

  test "with no node running on an offline host every operation says so" do
    configure_host(online?: fn -> false end)

    for op <- @ops do
      assert {:error, :not_running, :offline} = Custodian.call(op)
    end
  end

  test "the host is told of an endorsement, and not of a refused one" do
    test = self()
    configure_host(on_endorsed: fn -> send(test, :endorsed) end)
    owner = create_owner()
    {:ok, draft} = Custodian.call(:draft)

    assert {:error, :refused, :malformed} = Custodian.call(:endorse, %{})
    refute_received :endorsed

    assert {:ok, %{status: "endorsed"}} = Custodian.call(:endorse, endorsement(owner, draft))
    assert_received :endorsed
  end
end
