defmodule Chat.Test.RecoveryNotificationFixtures do
  @moduledoc """
  External notifications in tests: signed proofs, and the webhook and Telegram
  channels stubbed through `Req.Test` under their module names.
  """

  import Chat.Test.RecoveryReleaseFixtures, only: [personal_sign: 2]

  alias Chat.Recovery.Notifications
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.Notifications.Webhook
  alias Chat.Recovery.OwnerProof
  alias Chat.TimeKeeper

  @doc "Request params proving `owner` for `purpose`; `:ts`, `:signer` and `:sig` override"
  def proof(owner, purpose, opts \\ []) do
    ts = Keyword.get(opts, :ts, TimeKeeper.now_unix())
    signer = Keyword.get(opts, :signer, owner)
    sig = purpose |> OwnerProof.message(owner.address, ts) |> personal_sign(signer.key)

    %{"wallet" => owner.address, "ts" => ts, "sig" => Keyword.get(opts, :sig, sig)}
  end

  @doc "Routes the webhook and Telegram requests to `Req.Test` stubs for the test"
  def stub_channels do
    for module <- [Webhook, Telegram] do
      previous = Application.get_env(:chat, module)
      Application.put_env(:chat, module, req_options: [plug: {Req.Test, module}])
      ExUnit.Callbacks.on_exit(fn -> restore(module, previous) end)
    end

    :ok
  end

  defp restore(module, nil), do: Application.delete_env(:chat, module)
  defp restore(module, previous), do: Application.put_env(:chat, module, previous)

  @doc """
  Answers every webhook delivery with `status` and sends the test process
  `{:webhook, url, headers, body}`
  """
  def stub_webhook(status \\ 200) do
    test = self()

    Req.Test.stub(Webhook, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      url = "#{conn.scheme}://#{conn.host}#{conn.request_path}"
      send(test, {:webhook, url, Map.new(conn.req_headers), body})
      Plug.Conn.send_resp(conn, status, "")
    end)
  end

  @doc """
  Answers Bot API calls with `answer.(method, params)` (a result, or
  `{:error, status}`) and sends the test process `{:telegram, method, params}`
  """
  def stub_telegram(answer \\ fn _method, _params -> %{} end) do
    test = self()

    Req.Test.stub(Telegram, fn conn ->
      method = conn.request_path |> String.split("/") |> List.last()
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = Jason.decode!(body)
      send(test, {:telegram, method, params})

      case answer.(method, params) do
        {:error, status} ->
          conn |> Plug.Conn.put_status(status) |> Req.Test.json(%{ok: false, description: "no"})

        result ->
          Req.Test.json(conn, %{ok: true, result: result})
      end
    end)
  end

  @doc "A webhook subscription of `owner` at `url`; returns its id"
  def subscribe_webhook(owner, url \\ "https://hooks.example.com/alerts") do
    {:ok, %{id: id}} = Notifications.subscribe(owner.address, "webhook", url)
    id
  end

  @doc "A Telegram subscription of `owner` for `chat_id`; returns its id"
  def subscribe_telegram(owner, chat_id \\ "4242") do
    {:ok, id} = Notifications.subscribe_chat(owner.address, chat_id)
    id
  end
end
