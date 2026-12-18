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

  # A signed request that does not prove its signer, now and once
  @unauthenticated [
    :stale,
    :future,
    :invalid_signature,
    :recipient_mismatch,
    :owner_mismatch,
    :nonce_used
  ]

  # A deposit the secret's state or the node's holding does not take now
  @conflict [:not_newer, :stale_version, :recovery_in_progress, :unknown_round_state, :revoked]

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
      end

    conn
    |> put_status(status)
    |> json(body)
  end

  defp refusal_status(reason) do
    case reason do
      _ when reason in [:not_owner, :bad_signature, :not_allowed] -> 403
      _ when reason in @conflict -> 409
      # Well formed and signed, but this host's clock says otherwise
      :issued_in_future -> 422
      _ when reason in [:malformed, :undecryptable, :invalid_url, :foreign_gateway] -> 400
      :too_large -> 413
      _ when reason in @unauthenticated -> 401
      :not_held -> 404
      :too_many_claims -> 429
      :chain_bad_answer -> 502
    end
  end
end
