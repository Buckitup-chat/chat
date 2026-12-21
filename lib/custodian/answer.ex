defmodule Custodian.Answer do
  @moduledoc """
  A `Custodian.call/2` result as the node's routes answer it: a status and a
  JSON body. `/recovery/node/*` and the device's end of a gateway tunnel
  (`Chat.Recovery.TunnelClient`) both answer through it, so a request through
  a tunnel gets what a direct one would.

  With no node running the answer is `503` and why. A running node that cannot
  reach the chain or its store answers `503` too.
  """

  @refusals %{
    malformed: 400,
    undecryptable: 400,
    invalid_url: 400,
    foreign_gateway: 400,
    # A signed request that does not prove its signer, now and once
    stale: 401,
    future: 401,
    invalid_signature: 401,
    recipient_mismatch: 401,
    owner_mismatch: 401,
    nonce_used: 401,
    not_owner: 403,
    bad_signature: 403,
    not_allowed: 403,
    not_held: 404,
    # A deposit the secret's state or the node's holding does not take now
    not_newer: 409,
    stale_version: 409,
    recovery_in_progress: 409,
    unknown_round_state: 409,
    revoked: 409,
    too_large: 413,
    # Well formed and signed, but this host's clock says otherwise
    issued_in_future: 422,
    too_many_claims: 429,
    chain_bad_answer: 502
  }

  @doc "Every reason a node refuses a request with"
  @spec refusals() :: [atom()]
  def refusals, do: Map.keys(@refusals)

  @doc "The status and body for `result`"
  @spec to_http({:ok, map()} | {:error, :not_running | :refused, atom()}) :: {100..599, map()}
  def to_http(result) do
    case result do
      {:ok, answer} -> {200, answer}
      {:error, :not_running, reason} -> {503, %{error: "not_running", reason: reason}}
      {:error, :refused, reason} -> {Map.fetch!(@refusals, reason), %{error: reason}}
    end
  end
end
