defmodule Chat.Recovery.Gateway.Registration do
  @moduledoc """
  The checks a gateway runs on a node's registration and on every newer
  descriptor it sends over its tunnel (`pq_recovery_node_gateway` §
  Registration).

  A registration proves the node key over this gateway's challenge and host:

      SHA3-256("buckitup/recovery-tunnel/v1\\n" || host || "\\n" || challenge)

  so a proof made for one gateway fails at any other.

  The node comes back with `proven`: whether the gateway proved its operator
  (it has the operator's card and the card's key made `operator_sig`). Limits
  count only proven operators by name (`Chat.Recovery.Gateway.Tunnels`).

  Under `vouched` the operator must be proven and vouched for by the gateway's
  owner (`Chat.Recovery.Gateway.Gating`). Under `open` any valid descriptor
  goes; `operator_sig` is still checked when the card is here.

  Refusal reasons: `malformed`, `bad_signature`, `not_in_urls`,
  `unknown_operator`, `not_vouched`.
  """

  alias Chat.Data.User
  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Gateway.Gating
  alias Custodian.Descriptor

  @proof_format "buckitup/recovery-tunnel/v1"

  @type gateway :: %{host: String.t(), policy: :open | :vouched}
  @type node_info :: %{
          id: String.t(),
          operator: String.t(),
          pubkey: binary(),
          proven: boolean()
        }
  @type reason :: :malformed | :bad_signature | :not_in_urls | :unknown_operator | :not_vouched

  @doc "The bytes a node signs to register at the gateway `host`"
  @spec proof_bytes(String.t(), binary()) :: binary()
  def proof_bytes(host, challenge), do: Enum.join([@proof_format, host, challenge], "\n")

  @doc "Checks `descriptor` and the proof `sig` (`0x` hex) over `challenge`"
  @spec register(term(), term(), binary(), gateway()) :: {:ok, node_info()} | {:error, reason()}
  def register(descriptor, sig, challenge, gateway) do
    with {:ok, node} <- check(descriptor, gateway),
         {:key_proven, true} <- {:key_proven, key_proven?(node, sig, gateway.host, challenge)} do
      {:ok, node}
    else
      {:key_proven, false} -> {:error, :bad_signature}
      error -> error
    end
  end

  @doc "Checks a newer `descriptor` sent over the open tunnel of `node_id`"
  @spec update(term(), String.t(), gateway()) :: {:ok, node_info()} | {:error, reason()}
  def update(descriptor, node_id, gateway) do
    case check(descriptor, gateway) do
      {:ok, %{id: ^node_id}} = ok -> ok
      # The tunnel's proof is for another key
      {:ok, _another} -> {:error, :bad_signature}
      error -> error
    end
  end

  defp check(descriptor, gateway) do
    with {:ok, verification} <- verify(descriptor),
         node = node_info(descriptor, verification),
         {:listed, true} <-
           {:listed, Gateway.via_url(gateway.host, node.id) in descriptor["urls"]},
         :ok <- policy(gateway.policy, verification, node.operator) do
      {:ok, node}
    else
      {:listed, false} -> {:error, :not_in_urls}
      error -> error
    end
  end

  defp verify(descriptor) do
    case Descriptor.verify(descriptor, &operator_key/1) do
      {:ok, _verification} = ok ->
        ok

      {:error, shape} when shape in [:malformed, :invalid_url, :foreign_gateway] ->
        {:error, :malformed}

      {:error, _signature} ->
        {:error, :bad_signature}
    end
  end

  defp operator_key(user_hash) do
    with %{sign_pkey: sign_pkey} <- User.get_card(user_hash), do: sign_pkey
  end

  # `Descriptor.verify/2` has checked the form of every field read here
  defp node_info(
         %{"id" => id, "operator" => operator, "node_pubkey" => "0x" <> pubkey},
         verification
       ) do
    %{
      id: id,
      operator: operator,
      pubkey: Base.decode16!(pubkey, case: :mixed),
      proven: verification == :operator_verified
    }
  end

  defp key_proven?(node, "0x" <> sig, host, challenge) do
    case Base.decode16(sig, case: :mixed) do
      {:ok, signature} ->
        host |> proof_bytes(challenge) |> Descriptor.node_signature?(signature, node.pubkey)

      :error ->
        false
    end
  end

  defp key_proven?(_node, _sig, _host, _challenge), do: false

  defp policy(:open, _verification, _operator), do: :ok
  defp policy(:vouched, :operator_unknown, _operator), do: {:error, :unknown_operator}

  defp policy(:vouched, :operator_verified, operator),
    do: if(Gating.vouched?(operator), do: :ok, else: {:error, :not_vouched})
end
