defmodule ChatWeb.Recovery.NotificationsControllerTest do
  @moduledoc "Not async: the recovery config is one per VM."

  use ChatWeb.ConnCase, async: false
  use ChatWeb.DataCase, async: false

  import Chat.Test.RecoveryNotificationFixtures
  import Chat.Test.RecoveryReadApiFixtures, only: [configure_chain: 1]
  import Custodian.Test.ReleaseFixtures, only: [wallet: 0]

  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Repo
  alias Chat.TimeKeeper

  @url "https://hooks.example.com/alerts"
  @path "/recovery/api/notifications/subscriptions"

  setup do
    configure_chain(%{telegram_token: nil})
    %{owner: wallet()}
  end

  test "a webhook subscription: its secret once, then listed without target or secret",
       %{conn: conn, owner: owner} do
    assert %{"id" => id, "kind" => "webhook", "secret" => secret} =
             conn |> subscribe(owner) |> json_response(201)

    assert secret =~ ~r/\A[0-9a-f]{64}\z/
    assert [%{"id" => ^id, "kind" => "webhook"} = row] = conn |> list(owner) |> json_response(200)
    assert Map.keys(row) |> Enum.sort() == ~W(createdAt id kind)
    assert [] == conn |> list(wallet()) |> json_response(200)
  end

  test "the signature binds the target: one over another subscribes nothing",
       %{conn: conn, owner: owner} do
    body = owner |> proof({:subscribe, "webhook", @url}) |> Map.put("kind", "webhook")

    assert %{"message" => "signature does not match the wallet"} =
             conn
             |> post(@path, Map.put(body, "target", "https://evil.example.com/x"))
             |> json_response(401)

    assert [] == Repo.all(Subscription)
  end

  test "Telegram is refused over HTTP, and so are a bad kind or target",
       %{conn: conn, owner: owner} do
    assert %{"message" => "a telegram subscription is made" <> _} =
             conn
             |> subscribe(owner, %{"kind" => "telegram", "target" => "42"})
             |> json_response(400)

    assert %{"message" => "kind must be one of" <> _} =
             conn |> subscribe(owner, %{"kind" => "sms"}) |> json_response(400)

    assert %{"message" => "url must be https"} =
             conn |> subscribe(owner, %{"target" => "http://x.example.com"}) |> json_response(400)
  end

  test "oversized fields are refused before the proof is checked", %{conn: conn, owner: owner} do
    bad_sig = "0x" <> String.duplicate("11", 64) <> "1b"

    # With a signature over something else, a proof checked first would answer 401
    for {attrs, message} <- [
          {%{"target" => @url <> String.duplicate("a", 2048)},
           "target must be at most 2048 bytes"},
          {%{"kind" => String.duplicate("k", 2048)}, "kind must be one of"},
          {%{"sig" => bad_sig <> "00"}, "sig must be at most 132 bytes"}
        ] do
      refused = conn |> subscribe(owner, Map.merge(%{"sig" => bad_sig}, attrs))

      assert json_response(refused, 400)["message"] =~ message
    end

    assert [] == Repo.all(Subscription)
  end

  test "a target twice, or a sixth subscription, is a conflict", %{conn: conn, owner: owner} do
    assert conn |> subscribe(owner) |> json_response(201)

    assert %{"message" => "already subscribed" <> _} =
             conn |> subscribe(owner) |> json_response(409)

    for n <- 2..5,
        do: conn |> subscribe(owner, %{"target" => "#{@url}/#{n}"}) |> json_response(201)

    assert %{"message" => "a wallet holds at most 5" <> _} =
             conn |> subscribe(owner, %{"target" => "#{@url}/6"}) |> json_response(409)
  end

  test "a server that sends nothing takes no subscription, and still lists and deletes",
       %{conn: conn, owner: owner} do
    %{"id" => id} = conn |> subscribe(owner) |> json_response(201)
    configure_chain(%{telegram_token: nil, notifications: false})

    assert %{"message" => "Notifications are not enabled on this server"} =
             conn |> subscribe(owner, %{"target" => "#{@url}/2"}) |> json_response(503)

    assert [%{"id" => ^id}] = conn |> list(owner) |> json_response(200)
    assert conn |> delete_sub(owner, id) |> json_response(200)
  end

  test "unsubscribing takes a proof naming that one subscription", %{conn: conn, owner: owner} do
    %{"id" => id} = conn |> subscribe(owner) |> json_response(201)
    read_sig = proof(owner, :read)["sig"]

    assert conn |> delete_sub(owner, id, sig: read_sig) |> json_response(401)

    assert %{"message" => "no such subscription"} =
             conn |> delete_sub(wallet(), id) |> json_response(404)

    assert conn |> delete_sub(owner, "nope") |> json_response(404)

    assert %{"deleted" => true} == conn |> delete_sub(owner, id) |> json_response(200)
    assert [] == conn |> list(owner) |> json_response(200)
  end

  test "a stale, future or foreign proof is refused", %{conn: conn, owner: owner} do
    now = TimeKeeper.now_unix()

    assert %{"message" => "stale proof" <> _} =
             conn |> list(owner, ts: now - 301) |> json_response(401)

    assert %{"message" => "ts is in the future"} =
             conn |> list(owner, ts: now + 31) |> json_response(401)

    assert conn |> list(owner, signer: wallet()) |> json_response(401)
    assert conn |> get(@path <> "?wallet=nope&ts=1&sig=0x00") |> json_response(400)
    assert conn |> get(@path <> "?wallet=#{owner.address}&ts=1") |> json_response(400)
  end

  describe "a Telegram link" do
    test "is refused while this server has no bot", %{conn: conn, owner: owner} do
      assert %{"message" => "Telegram is not configured on this server"} =
               conn
               |> post("/recovery/api/notifications/telegram/link", proof(owner, :link))
               |> json_response(503)
    end
  end

  defp subscribe(conn, owner, attrs \\ %{}, opts \\ []) do
    kind = Map.get(attrs, "kind", "webhook")
    target = Map.get(attrs, "target", @url)
    body = owner |> proof({:subscribe, kind, target}, opts) |> Map.merge(attrs)

    conn |> post(@path, Map.merge(%{"kind" => kind, "target" => target}, body))
  end

  defp list(conn, owner, opts \\ []),
    do: conn |> get(@path <> "?" <> URI.encode_query(proof(owner, :read, opts)))

  defp delete_sub(conn, owner, id, opts \\ []) do
    query = owner |> proof({:unsubscribe, id}, opts) |> URI.encode_query()
    conn |> delete("#{@path}/#{id}?#{query}")
  end
end
