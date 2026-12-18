defmodule ChatWeb.Recovery.NodeController do
  @moduledoc """
  `/recovery/node/*`: the custodian node, reached through `Custodian.call/2`.

  With no node running the routes that need one answer `503` and why. A holding
  check must not answer `404` then: a client would take the share for lost. A
  running node that cannot reach the chain or its store answers `503` too.

  `/endorsement` takes no session: only the device owner can make an endorsement
  that passes (`Custodian.Endorsement`).
  """

  use ChatWeb, :controller

  # A release request that does not prove its recipient, now and once
  @unauthenticated [:stale, :future, :invalid_signature, :recipient_mismatch, :nonce_used]

  def health(conn, _params), do: run(conn, :health)
  def info(conn, _params), do: run(conn, :info)
  def deposit(conn, params), do: run(conn, :deposit, params)
  def release(conn, params), do: run(conn, :release, params)
  def holding(conn, params), do: run(conn, :holding, params)
  def endorsement_draft(conn, _params), do: run(conn, :draft)
  def endorse(conn, params), do: run(conn, :endorse, params)

  defp run(conn, op, args \\ %{}) do
    {status, body} =
      case Custodian.call(op, args) do
        {:ok, answer} -> {200, answer}
        {:error, :not_running, reason} -> {503, %{error: "not_running", reason: reason}}
        {:error, :refused, reason} -> {refusal_status(reason), %{error: reason}}
        {:error, :not_implemented} -> {501, %{error: "not_implemented"}}
      end

    conn
    |> put_status(status)
    |> json(body)
  end

  defp refusal_status(reason) do
    case reason do
      _ when reason in [:not_owner, :bad_signature, :not_allowed] -> 403
      :not_newer -> 409
      # Well formed and signed, but this host's clock says otherwise
      :issued_in_future -> 422
      _ when reason in [:malformed, :invalid_url, :foreign_gateway] -> 400
      _ when reason in @unauthenticated -> 401
      :not_held -> 404
      :chain_bad_answer -> 502
    end
  end
end
