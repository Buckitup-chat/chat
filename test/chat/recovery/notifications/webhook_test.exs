defmodule Chat.Recovery.Notifications.WebhookTest do
  @moduledoc "Not async: the channel's stub config is one per VM."

  use ExUnit.Case, async: false

  import Chat.Test.RecoveryNotificationFixtures

  alias Chat.Recovery.Notifications.Subscription
  alias Chat.Recovery.Notifications.Webhook

  test "a public https URL is a target" do
    assert :ok == Webhook.validate_target("https://hooks.example.com/alerts?x=1")
    assert :ok == Webhook.validate_target("https://93.184.216.34/hook")
    assert :ok == Webhook.validate_target("https://[2606:2800:220:1::1]/hook")
    assert :ok == Webhook.validate_target("https://[::ffff:93.184.216.34]/hook")
  end

  test "what is not a public https URL is refused, with its reason" do
    [
      {"not a url", "target must be a URL"},
      {"https://", "target must be a URL"},
      {"http://hooks.example.com", "url must be https"},
      {"https://user:pass@hooks.example.com", "url must not carry credentials"},
      {"https://localhost/hook", "url must name a public host"},
      {"https://api.localhost/hook", "url must name a public host"},
      {"https://intranet/hook", "url must name a public host"},
      {"https://127.0.0.1/hook", "url must not point at a private or local address"},
      {"https://10.1.2.3/hook", "url must not point at a private or local address"},
      {"https://169.254.169.254/latest", "url must not point at a private or local address"},
      {"https://192.168.0.1./hook", "url must not point at a private or local address"},
      {"https://198.18.0.1/hook", "url must not point at a private or local address"},
      {"https://224.0.0.1/hook", "url must not point at a private or local address"},
      {"https://255.255.255.255/hook", "url must not point at a private or local address"},
      {"https://[::1]/hook", "url must not point at a private or local address"},
      {"https://[fd00::1]/hook", "url must not point at a private or local address"},
      {"https://[::ffff:10.0.0.1]/hook", "url must not point at a private or local address"},
      {"https://[fe80::1]/hook", "url must not point at a private or local address"},
      {"https://[2002:a00:1::1]/hook", "url must not point at a private or local address"},
      {"https://[2001::1]/hook", "url must not point at a private or local address"},
      {"https://[ff02::1]/hook", "url must not point at a private or local address"},
      {"https://[64:ff9b::a00:1]/hook", "url must not point at a private or local address"},
      {"https://127.1/", "url must not point at a private or local address"},
      {"https://10.1/hook", "url must not point at a private or local address"},
      {"https://0x7f.1/", "url must not point at a private or local address"},
      {"https://2130706433/", "url must not point at a private or local address"},
      {"https://[::7f00:1]/", "url must not point at a private or local address"},
      {"https://API.LOCALHOST/", "url must name a public host"}
    ]
    |> Enum.each(fn {target, reason} ->
      assert {:error, reason} == Webhook.validate_target(target), target
    end)
  end

  test "a delivery is a POST signed over the raw body, ts inside it and in a header" do
    stub_channels()
    stub_webhook()
    secret = Webhook.new_secret()

    assert :ok ==
             Webhook.deliver(hook("https://hooks.example.com/a", secret), %{type: "X"}, 1_700)

    assert_received {:webhook, "https://hooks.example.com/a", headers, body}
    assert %{"type" => "X", "ts" => 1_700} == Jason.decode!(body)
    assert headers["x-backitup-timestamp"] == "1700"
    assert headers["x-backitup-signature"] == Webhook.sign(secret, body)
    assert headers["content-type"] =~ "application/json"
  end

  test "a public name with a private address among its own gets no request" do
    for {addresses, reason} <- [
          {[{10, 0, 0, 5}], :private_address},
          {[{93, 184, 216, 34}, {0xFE80, 0, 0, 0, 0, 0, 0, 1}], :private_address},
          {[], :unresolved}
        ] do
      put_channel(Webhook, resolve: fn "10.0.0.5.nip.io" -> addresses end)
      stub_webhook()

      assert {:error, reason} == Webhook.deliver(hook("https://10.0.0.5.nip.io/a"), %{}, 1)
      refute_received {:webhook, _, _, _}
    end
  end

  test "an answer out of 2xx, a redirect included, fails the delivery" do
    stub_channels()

    for status <- [302, 404, 500] do
      stub_webhook(fn -> status end)
      assert {:error, {:status, ^status}} = Webhook.deliver(hook("https://h.example.com"), %{}, 1)
    end
  end

  test "the signature is HMAC-SHA256 in hex, as the TypeScript backend's" do
    assert "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8" ==
             Webhook.sign("key", "The quick brown fox jumps over the lazy dog")
  end

  defp hook(url, secret \\ "k"), do: %Subscription{kind: "webhook", target: url, secret: secret}
end
