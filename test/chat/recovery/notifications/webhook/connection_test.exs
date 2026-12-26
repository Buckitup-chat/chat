defmodule Chat.Recovery.Notifications.Webhook.ConnectionTest do
  @moduledoc "Deliveries to a local HTTPS server whose certificate names `hooks.example.com`."

  use ExUnit.Case, async: true

  import Plug.Conn

  alias Chat.Recovery.Notifications.Webhook.Connection

  @host "hooks.example.com"
  @loopback {127, 0, 0, 1}

  defmodule Receiver do
    @moduledoc false

    @behaviour Plug

    @impl true
    def init(answer), do: answer

    @impl true
    def call(conn, answer), do: answer.(conn)
  end

  setup_all do
    # Its own CA signs a certificate for @host
    extension = {:Extension, {2, 5, 29, 17}, false, [dNSName: String.to_charlist(@host)]}
    signed = [digest: :sha256, key: {:namedCurve, :secp256r1}]
    chain = %{root: signed, intermediates: [], peer: [{:extensions, [extension]} | signed]}

    %{server_config: server, client_config: client} =
      :public_key.pkix_test_data(%{server_chain: chain, client_chain: chain})

    %{server: Keyword.take(server, [:cert, :key, :cacerts]), trusted: client[:cacerts]}
  end

  test "goes to the given address under the URL's own host", ctx do
    test = self()

    port =
      serve(ctx, fn conn ->
        {:ok, body, conn} = read_body(conn)
        send(test, {:request, conn.method, conn.host, conn.request_path, conn.query_string, body})
        send_resp(conn, 204, "")
      end)

    assert {:ok, 204} == post(ctx, "https://#{@host}:#{port}/a?x=1")
    assert_received {:request, "POST", @host, "/a", "x=1", "{}"}
  end

  test "refuses a certificate of another host", ctx do
    port = serve(ctx, &send_resp(&1, 200, ""))

    assert {:error, %Mint.TransportError{reason: {:tls_alert, {_alert, message}}}} =
             post(ctx, "https://other.example.com:#{port}/")

    assert to_string(message) =~ "hostname_check_failed"
  end

  test "answers at the status, however long the body goes on", ctx do
    test = self()

    port =
      serve(ctx, fn conn ->
        conn = send_chunked(conn, 200)
        send(test, {:closed_after, endless(conn, 0)})
        conn
      end)

    assert {:ok, 200} == post(ctx, "https://#{@host}:#{port}/")
    assert_receive {:closed_after, _chunks}, 5_000
  end

  test "gives up on a server that does not answer", ctx do
    port = serve(ctx, fn _conn -> Process.sleep(:infinity) end)

    assert {:error, %Mint.TransportError{reason: :timeout}} ==
             post(ctx, "https://#{@host}:#{port}/", 300)
  end

  # Sends until the client closes
  defp endless(conn, sent) do
    case chunk(conn, String.duplicate("x", 65_536)) do
      {:ok, conn} -> endless(conn, sent + 1)
      {:error, _closed} -> sent
    end
  end

  defp serve(ctx, answer) do
    pid =
      start_supervised!(
        {Bandit,
         plug: {Receiver, answer},
         scheme: :https,
         ip: @loopback,
         port: 0,
         startup_log: false,
         thousand_island_options: [transport_options: ctx.server, shutdown_timeout: 10]}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(pid)
    port
  end

  defp post(ctx, url, timeout \\ 2_000) do
    Connection.post(@loopback, URI.parse(url), [], "{}",
      timeout: timeout,
      transport_opts: [cacerts: ctx.trusted]
    )
  end
end
