defmodule Custodian.DescriptorTest do
  @moduledoc "Not async: the node and its owner are one per VM."

  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.ReviewFixtures, only: [insert_user_card: 1]

  alias Custodian.Descriptor
  alias Custodian.Endorsement

  @vectors "test/fixtures/recovery/node_key_vectors.json" |> File.read!() |> Jason.decode!()
  @n 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141

  test "signs the bytes the SDK signs" do
    for {%{"message" => message}, i} <- Enum.with_index(@vectors["signatures"]) do
      assert message ==
               Descriptor.signed_bytes(%{
                 id: @vectors["id"],
                 urls: ["https://node.example/recovery/node"],
                 chain: "eip155:11155111",
                 contract: "0x" <> String.duplicate("ab", 20),
                 operator: "u_0f",
                 issued_at: 1_791_200_000 + i
               })
    end
  end

  describe "verify/1" do
    setup [:allow_node, :endorse_node]

    defp endorse_node(_) do
      owner = create_owner()
      {:ok, draft} = Endorsement.draft()
      :ok = owner |> endorsement(draft) |> Endorsement.accept()

      %{owner: owner, descriptor: descriptor()}
    end

    test "accepts an endorsed descriptor, and says if the operator is proven", ctx do
      assert {:ok, :operator_unknown} = Descriptor.verify(ctx.descriptor)

      insert_user_card(ctx.owner)
      assert {:ok, :operator_verified} = Descriptor.verify(ctx.descriptor)
    end

    test "refuses a descriptor changed after signing", %{descriptor: descriptor} do
      for {field, value} <- [
            {"urls", ["https://evil.example/recovery/node"]},
            {"chain", "eip155:1"},
            {"contract", "0x" <> String.duplicate("ab", 20)},
            {"operator", create_account().user_hash},
            {"issued_at", descriptor["issued_at"] + 1}
          ] do
        assert {:error, :bad_node_signature} =
                 descriptor |> Map.put(field, value) |> Descriptor.verify()
      end
    end

    test "refuses an id that is not the key's, and another signature form", ctx do
      wrong_id = Map.put(ctx.descriptor, "id", "n_" <> String.duplicate("0", 32))
      assert {:error, :wrong_id} = Descriptor.verify(wrong_id)

      high_s = Map.update!(ctx.descriptor, "node_sig", &with_high_s/1)
      assert {:error, :bad_node_signature} = Descriptor.verify(high_s)
    end

    defp with_high_s("0x" <> hex) do
      <<r::256, s::256>> = Base.decode16!(hex, case: :lower)

      "0x" <> Base.encode16(<<r::256, @n - s::256>>, case: :lower)
    end

    test "refuses a missing or foreign operator signature", %{owner: owner} = ctx do
      insert_user_card(owner)
      unsigned = Map.put(ctx.descriptor, "operator_sig", nil)
      assert {:error, :not_endorsed} = Descriptor.verify(unsigned)

      for signature <- ["", "!", Base.encode64("short"), Base.encode64(<<0::size(4627 * 8)>>)] do
        forged = Map.put(ctx.descriptor, "operator_sig", signature)
        assert {:error, :bad_operator_signature} = Descriptor.verify(forged)
      end
    end

    test "refuses fields that would give two descriptors the same bytes", ctx do
      for {field, value} <- [
            {"urls", []},
            {"urls", "https://node.example/recovery/node"},
            {"urls", ["https://node.example/recovery/node\neip155:1"]},
            {"urls", List.duplicate("https://node.example/recovery/node", 2)},
            {"chain", "eip155:1\n0x"},
            {"contract", "0x" <> String.duplicate("AB", 20)},
            {"operator", "u_0f"},
            {"issued_at", "1791200000"},
            {"issued_at", 1_791_200_000_000},
            {"node_sig", "0x00"},
            {"node_pubkey", nil}
          ] do
        assert {:error, reason} = ctx.descriptor |> Map.put(field, value) |> Descriptor.verify()
        assert reason in [:malformed, :invalid_url], "#{field}: #{inspect(value)}"
      end
    end

    test "refuses a public key that is not on the curve" do
      pubkey = <<2, 5::256>>

      off_curve = %{
        "node_pubkey" => "0x" <> Base.encode16(pubkey, case: :lower),
        "id" => Custodian.Id.from_pubkey(pubkey)
      }

      assert {:error, :bad_node_signature} =
               descriptor() |> Map.merge(off_curve) |> Descriptor.verify()
    end
  end

  # As a client gets it
  defp descriptor do
    {:ok, descriptor} = Endorsement.descriptor()
    descriptor |> Jason.encode!() |> Jason.decode!()
  end
end
