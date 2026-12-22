defmodule ChatWeb.ReviewBotStartUnexpectedTest do
  @moduledoc "POST /r/api/bot/start: an unexpected failure is logged, never echoed to the client."
  use ChatWeb.ConnCase, async: true

  import Chat.Test.ReviewBotFixtures, only: [unique_ip: 0]
  import ExUnit.CaptureLog
  import Support.Rewire

  alias Chat.Data.User

  defmodule PopOk do
    def context(_params), do: {:ok, %{challenge: "challenge", signature: "signature"}}
  end

  defmodule RunnerAlreadyStarted do
    def fetch_live_bot(bot_hash), do: {:ok, %{bot_hash: bot_hash, origin_hash: "origin"}}
    def start_by_origin(_bot, _sealed, _pop), do: {:error, {:already_started, self()}}
  end

  rewire(ChatWeb.ReviewBotController,
    IngestPop: PopOk,
    Runner: RunnerAlreadyStarted,
    as: Controller
  )

  test "answers 422 with a generic message and logs the reason", %{conn: conn} do
    log =
      capture_log(fn ->
        conn = Controller.start(%{conn | remote_ip: unique_ip()}, params())

        assert json_response(conn, 422) == %{"error" => "Cannot start the bot"}
      end)

    assert log =~ "already_started"
  end

  defp params do
    %{
      "bot_hash" =>
        "Bot" |> User.generate_pq_identity() |> User.extract_pq_card() |> Map.get(:user_hash),
      "secret_b64" => Base.encode64("secret", padding: false),
      "encrypted_identity_b64" => Base.encode64("identity", padding: false)
    }
  end
end
