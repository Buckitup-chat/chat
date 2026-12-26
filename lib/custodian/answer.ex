defmodule Custodian.Answer do
  @moduledoc """
  A `Custodian.call/2` result as the node's routes answer it: a status and a
  JSON body. `/recovery/node/*` and the device's end of a gateway tunnel
  (`Chat.Recovery.TunnelClient`) both answer through it, so a request through
  a tunnel gets what a direct one would.

  With no node running the answer is `503` and why. A running node that cannot
  reach the chain or its store answers `503` too.
  """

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

  @doc "The status and body for `result`"
  @spec to_http({:ok, map()} | {:error, :not_running | :refused, atom()}) :: {100..599, map()}
  def to_http(result) do
    case result do
      {:ok, answer} -> {200, answer}
      {:error, :not_running, reason} -> {503, %{error: "not_running", reason: reason}}
      {:error, :refused, reason} -> {refusal_status(reason), %{error: reason}}
    end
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
