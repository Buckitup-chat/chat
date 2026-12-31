defmodule Custodian.StoreTest do
  use Custodian.Test.DataCase, async: false

  import Custodian.Test.NodeFixtures, only: [fresh_nonce: 0]

  alias Custodian.KeyStore
  alias Custodian.Store
  alias Custodian.Store.Share

  @secret_id "0x" <> String.duplicate("ab", 32)
  @owner "0x" <> String.duplicate("0c", 20)
  @squatter "0x" <> String.duplicate("0d", 20)

  setup do
    :ok = KeyStore.load_or_create()
  end

  describe "put" do
    test "holds the deposit as received, replacing it with a newer or equal version" do
      assert :ok = Store.put(@secret_id, 1, "ecies-1", @owner, fresh_nonce())
      assert %Share{version: 1, share_ecies: "ecies-1"} = Store.holding(@secret_id)

      assert :ok = Store.put(@secret_id, 1, "ecies-1b", @owner, fresh_nonce())
      assert :ok = Store.put(@secret_id, 2, "ecies-2", @owner, fresh_nonce())
      assert [%Share{state: :promoted, version: 2, share_ecies: "ecies-2"}] = Repo.all(Share)
    end

    test "refuses a version below the promoted one or the owner's own claim" do
      :ok = Store.put(@secret_id, 2, "ecies-2", @owner, fresh_nonce())
      :ok = Store.stage(@secret_id, 4, "ecies-4", @owner, fresh_nonce())

      assert {:error, :stale_version} = Store.put(@secret_id, 1, "ecies-1", @owner, fresh_nonce())
      assert {:error, :stale_version} = Store.put(@secret_id, 3, "ecies-3", @owner, fresh_nonce())
      assert %Share{version: 2, share_ecies: "ecies-2"} = Store.holding(@secret_id)
    end

    test "keeps a version past 32 bits" do
      assert :ok = Store.put(@secret_id, 3_000_000_000, "ecies-big", @owner, fresh_nonce())
      assert %Share{version: 3_000_000_000} = Store.holding(@secret_id)
    end

    test "a squatter's claim, however new, does not stand in the owner's way" do
      :ok = Store.stage(@secret_id, 99, "squat", @squatter, fresh_nonce())

      assert :ok = Store.put(@secret_id, 1, "ecies-1", @owner, fresh_nonce())
      assert [%Share{depositor: @owner, state: :promoted}] = Repo.all(Share)
    end

    test "takes ids and addresses in either case" do
      checksummed = String.replace(@owner, "c", "C")

      assert :ok =
               Store.put(
                 "0x" <> String.duplicate("AB", 32),
                 1,
                 "ecies-1",
                 checksummed,
                 fresh_nonce()
               )

      assert %Share{secret_id: @secret_id, depositor: @owner} = Store.holding(@secret_id)
    end
  end

  describe "stage" do
    test "files a claim per depositor, and a claim is not a holding" do
      assert :ok = Store.stage(@secret_id, 1, "squat", @squatter, fresh_nonce())
      assert :ok = Store.stage(@secret_id, 1, "ecies-1", @owner, fresh_nonce())

      assert nil == Store.holding(@secret_id)
      assert 2 == Repo.aggregate(Share, :count)
    end

    test "replaces the depositor's claim unless it is newer" do
      :ok = Store.stage(@secret_id, 2, "ecies-2", @owner, fresh_nonce())

      assert {:error, :stale_version} =
               Store.stage(@secret_id, 1, "ecies-1", @owner, fresh_nonce())

      assert :ok = Store.stage(@secret_id, 3, "ecies-3", @owner, fresh_nonce())
      assert [%Share{version: 3, share_ecies: "ecies-3"}] = Repo.all(Share)
    end
  end

  describe "promote" do
    test "keeps the owner's claim and drops the others" do
      :ok = Store.stage(@secret_id, 9, "squat", @squatter, fresh_nonce())
      :ok = Store.stage(@secret_id, 1, "ecies-1", @owner, fresh_nonce())

      assert :ok = Store.promote(@secret_id, @owner)
      assert [%Share{state: :promoted, depositor: @owner, version: 1}] = Repo.all(Share)
    end

    test "without a claim of the owner leaves nothing staged" do
      :ok = Store.stage(@secret_id, 1, "squat", @squatter, fresh_nonce())

      assert {:error, :no_claim} = Store.promote(@secret_id, @owner)
      assert [] == Repo.all(Share)
    end

    test "never replaces a newer promoted share" do
      :ok = Store.put(@secret_id, 3, "ecies-3", @owner, fresh_nonce())
      :ok = Store.stage(@secret_id, 2, "ecies-2", @owner, fresh_nonce())

      assert {:error, :stale_version} = Store.promote(@secret_id, @owner)
      assert [%Share{state: :promoted, version: 3}] = Repo.all(Share)
    end
  end

  describe "check_format" do
    test "accepts the store the migrations made" do
      assert :ok = Store.check_format()
    end

    test "refuses a store a newer node has migrated" do
      Repo.query!("UPDATE recovery_node_meta SET store_format = store_format + 1")

      assert {:error, {:store_format, 3}} = Store.check_format()
    end

    test "tells an older store from an unusable one: its migrations have not run yet" do
      Repo.query!("UPDATE recovery_node_meta SET store_format = 0")

      assert {:error, :not_migrated} = Store.check_format()
    end

    test "refuses a store without a format" do
      Repo.query!("DELETE FROM recovery_node_meta")

      assert {:error, {:store_format, nil}} = Store.check_format()
    end
  end
end
