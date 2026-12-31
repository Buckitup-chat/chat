defmodule ChatWeb.Router.RecoveryRoutes do
  @moduledoc """
  Routes of the recovery services under `/recovery` (`pq_recovery_services`).

  Expanded at the top level of `ChatWeb.Router` with `recovery_routes/0`, which
  must stay before the router's catch-all: what no service serves here answers
  JSON, never the SPA.
  """

  defmacro recovery_routes do
    quote do
      pipeline :recovery_api do
        plug CORSPlug, origin: "*"

        # The largest request, a deposit, takes 17 KB. 64 KiB is also what a gateway
        # forwards by default: a larger `:max_body` of its needs more here too.
        plug ChatWeb.Plugs.JsonParsers,
          parsers: [:json],
          length: 64 * 1024,
          pass: ["*/*"],
          json_decoder: Phoenix.json_library()

        plug :put_format, "json"
      end

      # Services add their routes to the sub-scopes
      scope "/recovery", ChatWeb.Recovery do
        pipe_through :recovery_api

        # Read API and notifications
        scope "/api" do
          get "/health", ReadController, :health
          get "/secrets", ReadController, :secrets
          get "/secrets/:id", ReadController, :secret
          get "/secrets/:id/guardians", ReadController, :guardians
          get "/secrets/:id/shares/:stealth_address", ReadController, :share
          get "/secrets/:id/can-decrypt", ReadController, :can_decrypt
          get "/secrets/:id/round-state", ReadController, :round_state
          get "/meta-address", ReadController, :meta_address
          get "/events", ReadController, :events
          get "/alerts", ReadController, :alerts
          post "/notifications/subscriptions", NotificationsController, :subscribe
          get "/notifications/subscriptions", NotificationsController, :index
          delete "/notifications/subscriptions/:id", NotificationsController, :delete
          post "/notifications/telegram/link", NotificationsController, :telegram_link
        end

        # Custodian node
        scope "/node" do
          get "/health", NodeController, :health
          get "/info", NodeController, :info
          get "/endorsement/draft", NodeController, :endorsement_draft
          post "/endorsement", NodeController, :endorse
          post "/shares", NodeController, :deposit
          get "/shares/:id", NodeController, :holding
          post "/shares/:id/release", NodeController, :release
        end

        # Gateway to nodes behind NAT: /tunnel and /via/:node_id/*path
        get "/tunnel", TunnelController, :connect
        get "/via/:node_id/*path", ViaController, :forward
        post "/via/:node_id/*path", ViaController, :forward

        options "/*path", NotFoundController, :options
        match :*, "/*path", NotFoundController, :show
      end
    end
  end
end
