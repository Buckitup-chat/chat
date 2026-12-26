defmodule Custodian.KeyStore.CubDbTest do
  @moduledoc "Not async: the store has one name per VM."

  use Custodian.Test.DataCase, async: false

  import ExUnit.CaptureLog

  alias Custodian.Descriptor
  alias Custodian.KeyStore.CubDb
  alias RecoveryCore.Ecies

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    data_dir = Path.join(dir, "node")
    start_supervised!({CubDb, data_dir: data_dir})

    %{data_dir: data_dir}
  end

  test "makes a key once and keeps it where a restart finds it", %{data_dir: data_dir} do
    assert :ok = CubDb.load_or_create()
    id = CubDb.id()

    assert id =~ ~r/\An_[0-9a-f]{32}\z/
    assert :ok = CubDb.load_or_create()
    assert id == CubDb.id()

    stop_supervised!(CubDb)
    start_supervised!({CubDb, data_dir: data_dir})
    assert id == CubDb.id()
  end

  test "its directory is readable by this OS user only", %{data_dir: data_dir} do
    assert %File.Stat{mode: mode} = File.stat!(data_dir)
    assert Bitwise.band(mode, 0o777) == 0o700
  end

  test "signs so that its public key verifies, with a low s" do
    CubDb.load_or_create()
    message = "buckitup/recovery-node/v1\ntest"

    assert <<_::512>> = signature = CubDb.sign(message)
    assert Descriptor.node_signature?(message, signature, CubDb.public_key())
  end

  test "decrypts what was encrypted to the node's public key" do
    CubDb.load_or_create()

    assert {:ok, "share"} = "share" |> Ecies.encrypt(CubDb.public_key()) |> CubDb.decrypt()
  end

  test "keeps the newest endorsement" do
    assert CubDb.endorsement() == nil
    assert :ok = CubDb.put_endorsement(%{issued_at: 2})
    assert {:error, :not_newer} = CubDb.put_endorsement(%{issued_at: 2})
    assert {:error, :not_newer} = CubDb.put_endorsement(%{issued_at: 1})
    assert %{issued_at: 2} = CubDb.endorsement()
  end

  test "makes no key while it cannot tell whether there are shares" do
    Repo.query!("ALTER TABLE recovery_node_shares RENAME TO recovery_node_shares_away")

    assert capture_log(fn ->
             assert {:error, :store_unavailable} = CubDb.load_or_create()
           end) =~ "store unavailable"

    assert_raise RuntimeError, ~r/no key/, fn -> CubDb.id() end
  end

  test "raises without a key" do
    assert_raise RuntimeError, ~r/no key/, fn -> CubDb.id() end
  end
end
