defmodule ChatWeb.Recovery.NodeEndorsementTest do
  @moduledoc "Not async: the node and its owner are one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReadGateHelpers, only: [put_gate: 2]
  import Chat.Test.RecoveryNodeFixtures
  import Chat.Test.RecoveryWitnessFixtures

  alias Chat.DeviceId
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Recovery.Connectivity
  alias Custodian.Descriptor
  alias Custodian.Runner

  setup :allow_node

  setup do
    owner = create_owner()
    vouch_for_witness(owner)

    %{owner: owner}
  end

  test "the owner's endorsement, without a session, starts the node", %{conn: conn, owner: owner} do
    assert %{"operator_sig" => nil, "reason" => "not_endorsed"} = info(conn)

    draft = draft(conn)
    assert %{"current" => nil, "url_candidates" => []} = draft

    body = endorsement(owner, atomize(draft))
    assert %{"status" => "endorsed"} == conn |> post_endorsement(body) |> json_response(200)

    assert %{"nodeId" => id} = conn |> get("/recovery/node/health") |> json_response(200)
    assert id == draft["id"]

    descriptor = info(conn)
    assert {:ok, :operator_verified} = Descriptor.verify(descriptor, &card_key(owner, &1))
    assert descriptor["operator"] == owner.user_hash
    refute Map.has_key?(descriptor, "reason")
    assert descriptor == draft(conn)["current"]
  end

  test "a running node answers its newest endorsement", %{conn: conn, owner: owner} do
    draft = conn |> draft() |> atomize()
    gateway = "https://gateway.example/recovery/via/#{draft.id}"
    conn |> post_endorsement(endorsement(owner, draft)) |> json_response(200)

    newer = endorsement(owner, draft, %{urls: [gateway], issued_at: 1_791_200_001})
    conn |> post_endorsement(newer) |> json_response(200)

    assert %{"urls" => [^gateway], "issued_at" => 1_791_200_001} = info(conn)
  end

  test "a refusal says why and starts nothing", %{conn: conn, owner: owner} do
    draft = conn |> draft() |> atomize()
    foreign = "https://gateway.example/recovery/via/n_" <> String.duplicate("0", 32)

    for {body, status, error} <- [
          {endorsement(create_account("Stranger"), draft), 403, "not_owner"},
          {endorsement(owner, draft, %{}, %{chain: "eip155:1"}), 403, "bad_signature"},
          {endorsement(owner, draft, %{issued_at: 99_999_999_999}), 422, "issued_in_future"},
          {endorsement(owner, draft, %{urls: [foreign]}), 400, "foreign_gateway"},
          {endorsement(owner, draft, %{urls: ["http://a.example"]}), 400, "invalid_url"},
          {%{}, 400, "malformed"}
        ] do
      assert %{"error" => error} == conn |> post_endorsement(body) |> json_response(status)
    end

    assert %{"reason" => "not_endorsed"} = info(conn)
    refute Process.whereis(Runner)

    conn |> post_endorsement(endorsement(owner, draft)) |> json_response(200)
    replay = conn |> post_endorsement(endorsement(owner, draft)) |> json_response(409)
    assert replay == %{"error" => "not_newer"}
  end

  test "the draft names the device and the KeyWitnessBot to vouch for", %{conn: conn} do
    assert %{"device_id" => device_id, "key_witness_bot" => bot} = draft(conn)

    assert device_id == DeviceId.id()
    assert bot["user_hash"] == KeyWitnessBot.user_hash()
    assert Base.decode64!(bot["sign_pkey"], padding: false) == KeyWitnessBot.sign_pkey()
  end

  for mode <- [:open, :guarded, :trust] do
    test "in #{mode} an endorsement without the owner's vouches is refused, the stored one kept",
         %{conn: conn, owner: owner} do
      put_gate(unquote(mode), owner)
      draft = conn |> draft() |> atomize()
      conn |> post_endorsement(endorsement(owner, draft)) |> json_response(200)
      stored = draft(conn)["current"]
      newer = endorsement(owner, draft, %{issued_at: 1_791_200_001})

      # One of the two is not enough
      revoke_witness(owner, [:dialog_keys])

      assert %{"error" => "witness_not_vouched"} ==
               conn |> post_endorsement(newer) |> json_response(403)

      assert stored == draft(conn)["current"]
    end
  end

  test "a host that may not run a node says so", %{conn: conn} do
    configure_node(%{node: false})
    disabled = %{"error" => "not_running", "reason" => "disabled"}

    assert disabled == conn |> get("/recovery/node/endorsement/draft") |> json_response(503)
    assert disabled == conn |> post_endorsement(%{}) |> json_response(503)
    assert disabled == conn |> get("/recovery/node/info") |> json_response(503)
  end

  # Helpers

  defp draft(conn), do: conn |> get("/recovery/node/endorsement/draft") |> json_response(200)
  defp info(conn), do: conn |> get("/recovery/node/info") |> json_response(200)

  defp post_endorsement(conn, body) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/recovery/node/endorsement", Jason.encode!(body))
    |> tap(fn _ -> await_node_start() end)
  end

  # The switch starts the node after a cast: these calls return once it did
  defp await_node_start do
    Connectivity.online?()
    await_node()
  end

  defp atomize(draft),
    do: Map.new(draft, fn {key, value} -> {String.to_existing_atom(key), value} end)

  defp card_key(%{user_hash: user_hash, sign_pkey: sign_pkey}, user_hash), do: sign_pkey
end
