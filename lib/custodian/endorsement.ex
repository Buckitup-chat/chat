defmodule Custodian.Endorsement do
  @moduledoc """
  The owner's opt-in (`pq_recovery_services` § The owner's endorsement). A node
  runs only once the device owner has signed its descriptor.

  The endorsement authenticates itself, so `accept/1` takes it from anyone. It
  builds the signed bytes from the node's own id, chain and contract, never from
  posted ones. A refused endorsement changes nothing.
  """

  alias Chat.NetworkSynchronization
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Recovery.Config
  alias Chat.TimeKeeper
  alias Custodian.Descriptor
  alias Custodian.KeyStore
  alias Custodian.NodeUrl

  # How far ahead of this host's clock an `issued_at` may be, in seconds: one
  # far in the future would outdate every later endorsement
  @max_ahead 24 * 60 * 60

  @type refusal ::
          :malformed
          | :invalid_url
          | :foreign_gateway
          | :not_owner
          | :bad_signature
          | :issued_in_future
          | :not_newer

  @doc "Whether this host may run a node at all: the deployment is set and the node is not switched off"
  @spec allowed?() :: boolean()
  def allowed?, do: Config.enabled?(:node) and Config.chain_id() != nil

  @doc "What the owner's client shows and signs. Makes the node key if there is none."
  @spec draft() :: {:ok, map()} | {:error, :disabled}
  def draft do
    with {:ok, node} <- identity() do
      {:ok,
       Map.merge(node, %{
         url_candidates:
           NodeUrl.candidates(own_base(), NetworkSynchronization.list_electric_peers(), node.id),
         current: KeyStore.AdminDb.endorsement()
       })}
    end
  end

  # A device serves under a name that is not public
  if Mix.target() == :host do
    defp own_base, do: ChatWeb.Endpoint.url()
  else
    defp own_base, do: nil
  end

  @doc "Stores the owner's endorsement, `args` as posted, if it passes every check"
  @spec accept(map()) :: :ok | {:error, :disabled | refusal()}
  def accept(args) do
    with {:ok, node} <- identity(),
         endorsement = Map.merge(node, posted(args)),
         :ok <- Descriptor.check_fields(endorsement),
         :ok <- check_owner_signed(endorsement),
         :ok <- check_issued_at(endorsement) do
      endorsement
      |> Map.put(:node_sig, node_signature(endorsement))
      |> KeyStore.AdminDb.put_endorsement()
    end
  end

  defp posted(args) do
    %{
      operator: args["operator"],
      urls: args["urls"],
      issued_at: args["issued_at"],
      operator_sig: args["operator_sig"]
    }
  end

  # The user hash is the hash of the card's `sign_pkey`, so the owner's record has the card's key
  defp check_owner_signed(%{operator: operator} = endorsement) do
    with %{user_hash: ^operator, sign_pkey: sign_pkey} <- OwnerBootstrap.owner(),
         true <- Descriptor.operator_signed?(endorsement, sign_pkey) do
      :ok
    else
      false -> {:error, :bad_signature}
      _ -> {:error, :not_owner}
    end
  end

  defp check_issued_at(%{issued_at: issued_at}) do
    if issued_at > TimeKeeper.now_unix() + @max_ahead,
      do: {:error, :issued_in_future},
      else: :ok
  end

  defp node_signature(endorsement) do
    signature = endorsement |> Descriptor.signed_bytes() |> KeyStore.AdminDb.sign()

    "0x" <> Base.encode16(signature, case: :lower)
  end

  @doc """
  Whether the stored endorsement lets this node run. One for another deployment
  or by a former owner does not.
  """
  @spec in_force?() :: boolean()
  def in_force? do
    # The endorsement first: asking must not make a key
    with %{operator: operator} = endorsement <- KeyStore.AdminDb.endorsement(),
         {:ok, node} <- identity() do
      Map.take(endorsement, Map.keys(node)) == node and OwnerBootstrap.owner?(operator)
    else
      _ -> false
    end
  end

  @doc "The node's descriptor. Before an endorsement is in force its signatures are `nil`."
  @spec descriptor() :: {:ok, map()} | {:error, :disabled}
  def descriptor do
    with {:ok, node} <- identity() do
      if in_force?(),
        do: {:ok, KeyStore.AdminDb.endorsement()},
        else: {:ok, unsigned(node)}
    end
  end

  defp unsigned(node) do
    %{urls: [], operator: nil, issued_at: nil, node_sig: nil, operator_sig: nil}
    |> Map.merge(node)
  end

  @doc "The node's descriptor once an endorsement is in force, `nil` before"
  @spec signed_descriptor() :: map() | nil
  def signed_descriptor do
    case descriptor() do
      {:ok, %{node_sig: "0x" <> _} = descriptor} -> descriptor
      _ -> nil
    end
  end

  defp identity do
    if allowed?() do
      KeyStore.AdminDb.load_or_create()

      {:ok,
       %{
         id: KeyStore.AdminDb.id(),
         chain: "eip155:#{Config.chain_id()}",
         contract: Config.secret_recovery_address() |> String.downcase(),
         node_pubkey: "0x" <> Base.encode16(KeyStore.AdminDb.public_key(), case: :lower)
       }}
    else
      {:error, :disabled}
    end
  end
end
