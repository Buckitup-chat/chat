defmodule Chat.Recovery.Gateway.RegistrationTest do
  use ChatWeb.DataCase, async: true

  import Chat.Test.RecoveryGatewayFixtures
  import Chat.Test.RecoveryNodeFixtures, only: [create_account: 0]
  import Chat.Test.ReviewFixtures, only: [insert_user_card: 1]

  alias Chat.Recovery.Gateway.Registration

  @challenge :crypto.strong_rand_bytes(32)

  setup do
    key = node_key()
    operator = create_account()

    %{key: key, operator: operator, descriptor: gateway_descriptor(key, operator)}
  end

  describe "register/4" do
    test "accepts a node proving its key over this gateway's challenge", ctx do
      proof = tunnel_proof(ctx.key, @challenge)

      assert {:ok, node} = Registration.register(ctx.descriptor, proof, @challenge, gateway())
      assert %{id: id, operator: operator} = node
      assert id == ctx.key.id
      assert operator == ctx.operator.user_hash
    end

    test "says whether the operator is proven: only with its card here", ctx do
      proof = tunnel_proof(ctx.key, @challenge)

      assert {:ok, %{proven: false}} =
               Registration.register(ctx.descriptor, proof, @challenge, gateway())

      insert_user_card(ctx.operator)

      assert {:ok, %{proven: true}} =
               Registration.register(ctx.descriptor, proof, @challenge, gateway())

      assert {:ok, %{proven: true}} =
               Registration.update(ctx.descriptor, ctx.key.id, gateway())
    end

    test "refuses a proof over another challenge", ctx do
      proof = tunnel_proof(ctx.key, :crypto.strong_rand_bytes(32))

      assert {:error, :bad_signature} =
               Registration.register(ctx.descriptor, proof, @challenge, gateway())
    end

    test "refuses a registration replayed to another gateway", ctx do
      proof = tunnel_proof(ctx.key, @challenge, "other-gw.example")

      assert {:error, :bad_signature} =
               Registration.register(ctx.descriptor, proof, @challenge, gateway())
    end

    test "refuses a proof by another key", ctx do
      proof = tunnel_proof(node_key(), @challenge)

      assert {:error, :bad_signature} =
               Registration.register(ctx.descriptor, proof, @challenge, gateway())
    end

    test "refuses a descriptor whose key does not hash to its id", ctx do
      descriptor =
        gateway_descriptor(ctx.key, ctx.operator, nil, %{"node_pubkey" => other_pubkey()})

      proof = tunnel_proof(ctx.key, @challenge)

      assert {:error, :bad_signature} =
               Registration.register(descriptor, proof, @challenge, gateway())
    end

    test "refuses a descriptor that does not list this gateway", ctx do
      urls = ["https://other-gw.example/recovery/via/" <> ctx.key.id]
      descriptor = gateway_descriptor(ctx.key, ctx.operator, urls)
      proof = tunnel_proof(ctx.key, @challenge)

      assert {:error, :not_in_urls} =
               Registration.register(descriptor, proof, @challenge, gateway())
    end

    test "refuses a malformed descriptor or proof", ctx do
      for {descriptor, proof} <- [
            {%{}, tunnel_proof(ctx.key, @challenge)},
            {"descriptor", tunnel_proof(ctx.key, @challenge)},
            {Map.put(ctx.descriptor, "chain", "eip155:0"), tunnel_proof(ctx.key, @challenge)}
          ] do
        assert {:error, :malformed} =
                 Registration.register(descriptor, proof, @challenge, gateway())
      end

      for proof <- [nil, "0xzz", "0x00", 42] do
        assert {:error, :bad_signature} =
                 Registration.register(ctx.descriptor, proof, @challenge, gateway())
      end
    end

    test "under `vouched`, refuses an operator whose card is not here", ctx do
      proof = tunnel_proof(ctx.key, @challenge)

      assert {:error, :unknown_operator} =
               Registration.register(ctx.descriptor, proof, @challenge, gateway(:vouched))
    end
  end

  describe "update/3" do
    test "accepts a newer descriptor of the tunnel's node", ctx do
      newer = gateway_descriptor(ctx.key, ctx.operator, nil, %{})

      assert {:ok, %{id: id}} = Registration.update(newer, ctx.key.id, gateway())
      assert id == ctx.key.id
    end

    test "refuses one without this gateway, and one of another node", ctx do
      direct = gateway_descriptor(ctx.key, ctx.operator, ["https://node.example/recovery/node"])
      assert {:error, :not_in_urls} = Registration.update(direct, ctx.key.id, gateway())

      another = gateway_descriptor(node_key(), ctx.operator)
      assert {:error, :bad_signature} = Registration.update(another, ctx.key.id, gateway())
    end
  end

  defp other_pubkey, do: "0x" <> Base.encode16(node_key().public, case: :lower)
end
