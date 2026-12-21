defmodule Custodian.KeyStore do
  @moduledoc """
  Where a custodian node keeps its secp256k1 key, and what it does with it:
  signs its descriptors and the gateway's challenge on each tunnel registration
  (`pq_recovery_node_gateway`), and opens the deposits encrypted to it. The
  private key never leaves the store.

  A store lives apart from the shares, so a Postgres dump alone yields nothing.
  It is on one drive only: a node restored from a backup drive has its shares
  but not its key, and is lost. The threshold of the secrets covers that
  (`pq_recovery_services` § The rule: a node's shares never leave it). Do not
  fix it by keeping the key beside the shares.

  `Custodian.KeyStore.AdminDb` is the store of a node in the chat VM,
  `Custodian.KeyStore.CubDb` of a node in its own process. The functions of
  this module call the one of this host's mode.
  """

  alias Chat.Recovery.Config

  @type no_key :: :store_unusable | :store_unavailable

  @doc """
  Makes the node key unless the store has one. Call it before the node starts:
  the other functions raise without a key.

  A store that is not kept with the shares may be lost or new while they stay.
  It makes no key then: `:store_unusable`, or `:store_unavailable` while it
  cannot tell.
  """
  @callback load_or_create() :: :ok | {:error, no_key()}

  @doc "The node's public key, compressed."
  @callback public_key() :: <<_::264>>

  @doc "The node's id, see `Custodian.Id`."
  @callback id() :: String.t()

  @doc """
  ECDSA over SHA3-256 of `message`: `r‖s` with a low `s`.

  It signs whatever it is given, so `message` must start with the domain prefix
  of what is signed (e.g. `buckitup/recovery-node/v1`). A gateway's challenge
  passed in raw could be the bytes of a forged descriptor.
  """
  @callback sign(message :: binary()) :: <<_::512>>

  @doc "Opens a ciphertext encrypted to the node, see `Chat.Recovery.Ecies`."
  @callback decrypt(ciphertext :: String.t()) :: {:ok, binary()} | {:error, :invalid_ciphertext}

  @doc "The stored endorsed descriptor, see `Custodian.Endorsement`."
  @callback endorsement() :: map() | nil

  @doc """
  Stores an endorsed descriptor in place of an older one, atomically: of several
  at once the newest stays. The caller has checked it.
  """
  @callback put_endorsement(endorsement :: map()) :: :ok | {:error, :not_newer}

  @doc "The store of this host's node mode"
  @spec impl() :: module()
  def impl do
    case Config.node_mode() do
      :process -> Custodian.KeyStore.CubDb
      _ -> Custodian.KeyStore.AdminDb
    end
  end

  def load_or_create, do: impl().load_or_create()
  def public_key, do: impl().public_key()
  def id, do: impl().id()
  def sign(message), do: impl().sign(message)
  def decrypt(ciphertext), do: impl().decrypt(ciphertext)
  def endorsement, do: impl().endorsement()
  def put_endorsement(endorsement), do: impl().put_endorsement(endorsement)
end
