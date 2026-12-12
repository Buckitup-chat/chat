defmodule Custodian.KeyStore.AdminDbTest do
  @moduledoc "Not async: the node key is one key in the AdminDB all tests share."

  use ChatWeb.DataCase, async: false

  alias Chat.AdminDb
  alias Chat.Recovery.Ecies
  alias Custodian.KeyStore

  @vectors "test/fixtures/recovery/node_key_vectors.json" |> File.read!() |> Jason.decode!()
  @half_n div(0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141, 2)
  @key :recovery_node_key

  setup do
    delete_key()
    on_exit(&delete_key/0)
  end

  describe "load_or_create/0" do
    test "makes a key once" do
      assert :ok = KeyStore.AdminDb.load_or_create()
      id = KeyStore.AdminDb.id()

      assert id =~ ~r/\An_[0-9a-f]{32}\z/
      assert :ok = KeyStore.AdminDb.load_or_create()
      assert id == KeyStore.AdminDb.id()
    end

    test "leaves one key when called concurrently" do
      ids =
        1..20
        |> Task.async_stream(fn _ ->
          KeyStore.AdminDb.load_or_create()
          KeyStore.AdminDb.id()
        end)
        |> Enum.uniq()

      assert [{:ok, _}] = ids
    end

    @tag :tmp_dir
    test "keeps the key in the database file, where a restart finds it", %{tmp_dir: dir} do
      KeyStore.AdminDb.load_or_create()

      assert <<_::256>> = key = AdminDb.get(@key)
      assert key == read_from_copy(@key, Path.join(dir, "admin_db"))
    end

    # `test_helper.exs` removes the directory of the running AdminDB, so read a backup of it
    defp read_from_copy(key, dir) do
      :ok = CubDB.back_up(AdminDb.db(), dir)
      {:ok, copy} = CubDB.start_link(data_dir: dir, auto_compact: false)

      CubDB.get(copy, key)
    end

    test "writes nothing to Postgres" do
      report_queries()
      Repo.query!("SELECT 1")
      assert_received {:query, %{query: "SELECT 1"}}

      KeyStore.AdminDb.load_or_create()
      KeyStore.AdminDb.sign("message")

      assert [] == queries_with(AdminDb.get(@key))
    end

    # Reports the queries of every process: other tests' background queries
    # only matter when they carry the key
    defp report_queries do
      handler = {__MODULE__, self()}
      test_pid = self()

      :telemetry.attach(
        handler,
        [:chat, :repo, :query],
        fn _, _, metadata, _ -> send(test_pid, {:query, metadata}) end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler) end)
    end

    defp queries_with(key) do
      forms = [key, Base.encode16(key, case: :lower), Base.encode16(key)]

      reported_queries()
      |> Enum.filter(&carries?(&1, forms))
    end

    defp reported_queries do
      receive do
        {:query, metadata} -> [metadata | reported_queries()]
      after
        0 -> []
      end
    end

    defp carries?(%{query: query, params: params}, forms) do
      [query | params]
      |> Enum.any?(fn value ->
        is_binary(value) and Enum.any?(forms, &String.contains?(value, &1))
      end)
    end
  end

  test "raises without a key" do
    assert_raise RuntimeError, ~r/no key/, fn -> KeyStore.AdminDb.id() end
  end

  describe "with the key of the SDK vectors" do
    setup do
      AdminDb.put(@key, Base.decode16!(@vectors["private_key"], case: :lower))
    end

    test "answers the SDK's public key and id" do
      assert @vectors["public_key"] == Base.encode16(KeyStore.AdminDb.public_key(), case: :lower)
      assert @vectors["id"] == KeyStore.AdminDb.id()
    end

    test "signs as the SDK does, 64 bytes with a low s" do
      for %{"message" => message, "signature" => expected} <- @vectors["signatures"] do
        assert <<_r::256, s::256>> = signature = KeyStore.AdminDb.sign(message)
        assert s <= @half_n
        assert expected == Base.encode16(signature, case: :lower)
      end
    end
  end

  test "decrypts what was encrypted to the node's public key" do
    KeyStore.AdminDb.load_or_create()
    deposit = Ecies.encrypt("share", KeyStore.AdminDb.public_key())
    to_another = Ecies.encrypt("share", Curvy.generate_key() |> Curvy.Key.to_pubkey())

    assert {:ok, "share"} = KeyStore.AdminDb.decrypt(deposit)
    assert {:error, :invalid_ciphertext} = KeyStore.AdminDb.decrypt(to_another)
  end

  # Helpers

  defp delete_key, do: CubDB.delete(AdminDb.db(), @key)
end
