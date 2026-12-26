defmodule Custodian.Descriptor do
  @moduledoc """
  A node's descriptor (`pq_recovery_services` § The wire forms of v3): its id,
  URLs, deployment and operator, signed by the node and by the operator.

  The node answers it on `/recovery/node/info`; a gateway checks with `verify/2`
  the one a node presents.
  """

  alias Custodian.Id
  alias Custodian.NodeUrl
  alias Enigma.Secp256k1

  @format "buckitup/recovery-node/v1"
  @max_urls 16
  # Year 5138 in seconds: a timestamp in milliseconds would outdate every later one
  @max_issued_at 100_000_000_000
  @n Secp256k1.order()

  @type fields :: %{
          required(:id) => String.t(),
          required(:urls) => [String.t()],
          required(:chain) => String.t(),
          required(:contract) => String.t(),
          required(:operator) => String.t(),
          required(:issued_at) => pos_integer(),
          optional(atom()) => term()
        }

  @doc "The bytes both the node and its operator sign"
  @spec signed_bytes(fields()) :: binary()
  def signed_bytes(fields) do
    [
      @format,
      fields.id,
      Enum.join(fields.urls, " "),
      fields.chain,
      fields.contract,
      fields.operator,
      Integer.to_string(fields.issued_at)
    ]
    |> Enum.join("\n")
  end

  @doc """
  Whether every field has its exact form. Nothing else may be signed or
  verified: a newline or a space inside a field would give two descriptors the
  same bytes.
  """
  @spec check_fields(map()) :: :ok | {:error, :malformed | :invalid_url | :foreign_gateway}
  def check_fields(fields) do
    with %{id: "" <> id, urls: [_ | _] = urls, issued_at: issued_at} <- fields,
         true <- is_integer(issued_at) and issued_at > 0 and issued_at < @max_issued_at,
         true <- matches?(fields.chain, ~r/\Aeip155:[1-9][0-9]*\z/),
         true <- matches?(fields.contract, ~r/\A0x[0-9a-f]{40}\z/),
         true <- matches?(fields.operator, ~r/\Au_[0-9a-f]{128}\z/),
         true <- Enum.all?(urls, &is_binary/1) and Enum.uniq(urls) == urls,
         true <- length(urls) <= @max_urls do
      urls
      |> Enum.map(&NodeUrl.check(&1, id))
      |> Enum.find(:ok, &(&1 != :ok))
    else
      _ -> {:error, :malformed}
    end
  end

  defp matches?(value, regex), do: is_binary(value) and value =~ regex

  @doc """
  Verifies a descriptor as decoded from JSON. `operator_key` returns the public
  signing key on a user's card by its `user_hash`, or `nil` without such a card.

  `:operator_verified` when the operator's card is here and its key made
  `operator_sig`. `:operator_unknown` when there is no such card: then only the
  node's half is proven.
  """
  @spec verify(map(), (String.t() -> binary() | nil)) ::
          {:ok, :operator_verified | :operator_unknown}
          | {:error,
             :malformed
             | :invalid_url
             | :foreign_gateway
             | :wrong_id
             | :bad_node_signature
             | :not_endorsed
             | :bad_operator_signature}
  def verify(descriptor, operator_key) do
    with {:ok, fields} <- parse(descriptor),
         :ok <- check_fields(fields),
         :ok <- verify_node(fields) do
      verify_operator(fields, operator_key)
    end
  end

  defp parse(descriptor) do
    with %{"node_pubkey" => "0x" <> pubkey, "node_sig" => "0x" <> node_sig} <- descriptor,
         {:ok, <<prefix, _::binary-32>> = pubkey} when prefix in [2, 3] <-
           Base.decode16(pubkey, case: :mixed),
         {:ok, <<_::binary-64>> = node_sig} <- Base.decode16(node_sig, case: :mixed) do
      {:ok,
       %{
         id: descriptor["id"],
         urls: descriptor["urls"],
         chain: descriptor["chain"],
         contract: descriptor["contract"],
         operator: descriptor["operator"],
         issued_at: descriptor["issued_at"],
         node_pubkey: pubkey,
         node_sig: node_sig,
         operator_sig: descriptor["operator_sig"]
       }}
    else
      _ -> {:error, :malformed}
    end
  end

  defp verify_node(fields) do
    cond do
      Id.from_pubkey(fields.node_pubkey) != fields.id -> {:error, :wrong_id}
      not node_signed?(fields) -> {:error, :bad_node_signature}
      true -> :ok
    end
  end

  defp node_signed?(fields),
    do: node_signature?(signed_bytes(fields), fields.node_sig, fields.node_pubkey)

  @doc """
  Whether `signature` is the node key's over `message`, in the descriptor's form:
  ECDSA over SHA3-256, `r || s` with low `s`
  """
  @spec node_signature?(binary(), binary(), binary()) :: boolean()
  # A high `s` is refused: the wire form has one signature, not two
  def node_signature?(message, <<r::256, s::256>>, pubkey)
      when r in 1..(@n - 1)//1 and s in 1..div(@n, 2)//1 do
    signature = :public_key.der_encode(:"ECDSA-Sig-Value", {:"ECDSA-Sig-Value", r, s})

    # The digest given as is: `:crypto`'s spec lists no SHA-3 for ECDSA, so with
    # `:sha3_256` dialyzer takes the check for one that never passes
    :crypto.verify(:ecdsa, :sha256, {:digest, Enigma.Hash.hash(message)}, signature, [
      pubkey,
      :secp256k1
    ])
  rescue
    # The key is not a point on the curve
    ErlangError -> false
  end

  def node_signature?(_message, _signature, _pubkey), do: false

  defp verify_operator(%{operator_sig: nil}, _operator_key), do: {:error, :not_endorsed}

  defp verify_operator(fields, operator_key) do
    with "" <> sign_pkey <- operator_key.(fields.operator),
         true <- operator_signed?(fields, sign_pkey) do
      {:ok, :operator_verified}
    else
      nil -> {:ok, :operator_unknown}
      false -> {:error, :bad_operator_signature}
    end
  end

  @doc "Whether `operator_sig` (padded base64) is over these fields by the key `sign_pkey`"
  @spec operator_signed?(map(), binary()) :: boolean()
  def operator_signed?(fields, sign_pkey) do
    with "" <> encoded <- fields.operator_sig,
         {:ok, signature} <- Base.decode64(encoded) do
      fields |> signed_bytes() |> EnigmaPq.verify(signature, sign_pkey)
    else
      _ -> false
    end
  end
end
