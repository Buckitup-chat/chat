defmodule Chat.Test.RecoveryGatewayFixtures do
  @moduledoc "Nodes of their own keys, as a gateway sees them register"

  alias Chat.Recovery.Gateway
  alias Chat.Recovery.Gateway.Registration
  alias Custodian.Descriptor
  alias Custodian.Id
  alias Enigma.Secp256k1

  @host "gw.example"

  def gateway_host, do: @host

  def gateway(policy \\ :open), do: %{host: @host, policy: policy}

  @doc "Sets the gateway's config to `config` for the calling test, restored after it"
  def put_gateway_config(config) do
    previous = Application.get_env(:chat, Gateway)
    Application.put_env(:chat, Gateway, config)

    ExUnit.Callbacks.on_exit(fn ->
      if previous,
        do: Application.put_env(:chat, Gateway, previous),
        else: Application.delete_env(:chat, Gateway)
    end)
  end

  @doc "A node key: its private key, public key and id"
  def node_key do
    {private, public} = Secp256k1.generate_keys()

    %{private: private, public: public, id: Id.from_pubkey(public)}
  end

  @doc """
  A descriptor of `key` as the gateway receives it, endorsed by `operator` (an
  account), listing this gateway unless `urls` is given. `overrides` replace
  fields after signing.
  """
  def gateway_descriptor(key, operator, urls \\ nil, overrides \\ %{}) do
    key
    |> node_descriptor(operator, urls || [Gateway.via_url(@host, key.id)])
    |> Map.new(fn {field, value} -> {Atom.to_string(field), value} end)
    |> Map.merge(overrides)
  end

  @doc "A descriptor of `key` as the node itself keeps it, endorsed by `operator` with `urls`"
  def node_descriptor(key, operator, urls) do
    fields = %{
      id: key.id,
      urls: urls,
      chain: "eip155:11155111",
      contract: "0x" <> String.duplicate("ab", 20),
      operator: operator.user_hash,
      issued_at: 1_791_200_000
    }

    bytes = Descriptor.signed_bytes(fields)

    Map.merge(fields, %{
      node_pubkey: hex(key.public),
      node_sig: key |> sign(bytes) |> hex(),
      operator_sig: bytes |> EnigmaPq.sign(operator.sign_skey) |> Base.encode64()
    })
  end

  @doc "The proof `key` sends to register at `host` with `challenge`"
  def tunnel_proof(key, challenge, host \\ @host),
    do: key |> sign(Registration.proof_bytes(host, challenge)) |> hex()

  @doc "Signs as the node `key`'s store would (`Custodian.KeyStore.sign/1`)"
  def node_signer(key), do: &sign(key, &1)

  defp sign(key, message) do
    <<_recovery, signature::binary-size(64)>> =
      message
      |> Enigma.Hash.hash()
      |> Curvy.sign(key.private, hash: :none, normalize: true, compact: true)

    signature
  end

  defp hex(bytes), do: "0x" <> Base.encode16(bytes, case: :lower)
end
