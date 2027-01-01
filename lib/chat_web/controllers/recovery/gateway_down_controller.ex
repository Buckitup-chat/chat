defmodule ChatWeb.Recovery.GatewayDownController do
  @moduledoc """
  The answer of the gateway routes while no gateway runs here: `503` when one is
  enabled, as during a start, else `404`. On a `503` a client moves on to the
  node's next URL; a `404` to a holding check would read as a lost share.
  """

  use ChatWeb, :controller

  alias Chat.Recovery.Config
  alias ChatWeb.Recovery.NotFoundController

  def show(conn, params) do
    if Config.enabled?(:gateway) do
      conn
      |> put_status(503)
      |> json(%{error: "gateway_down"})
    else
      NotFoundController.show(conn, params)
    end
  end
end
