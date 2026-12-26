defmodule ChatWeb.Recovery.NodeController do
  @moduledoc """
  `/recovery/node/*`: the custodian node, reached through `Chat.Recovery.Node.call/2`.

  Statuses come from `Custodian.Answer`. With no node running the routes that
  need one answer `503` and why. A holding check must not answer `404` then: a
  client would take the share for lost.

  `/endorsement` takes no session: only the device owner can make an endorsement
  that passes (`Custodian.Endorsement`).
  """

  use ChatWeb, :controller

  alias Chat.Recovery.Node
  alias Custodian.Answer

  def health(conn, _params), do: run(conn, :health)
  def info(conn, _params), do: run(conn, :info)
  def deposit(conn, params), do: run(conn, :deposit, params)
  def release(conn, params), do: run(conn, :release, params)
  def holding(conn, params), do: run(conn, :holding, params)
  def endorsement_draft(conn, _params), do: run(conn, :draft)
  def endorse(conn, params), do: run(conn, :endorse, params)

  defp run(conn, op, args \\ %{}) do
    {status, body} = op |> Node.call(args) |> Answer.to_http()

    conn
    |> put_status(status)
    |> json(body)
  end
end
