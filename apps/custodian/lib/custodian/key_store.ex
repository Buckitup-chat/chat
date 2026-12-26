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

  The host names the store (`Custodian.Host`); the functions here call it.
  `Custodian.KeyStore.CubDb` is that of a node in its own process.
  """

  alias Custodian.Host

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

  @doc "Opens a ciphertext encrypted to the node, see `RecoveryCore.Ecies`."
  @callback decrypt(ciphertext :: String.t()) :: {:ok, binary()} | {:error, :invalid_ciphertext}

  @doc "The stored endorsed descriptor, see `Custodian.Endorsement`."
  @callback endorsement() :: map() | nil

  @doc """
  Stores an endorsed descriptor in place of an older one, atomically: of several
  at once the newest stays. The caller has checked it.
  """
  @callback put_endorsement(endorsement :: map()) :: :ok | {:error, :not_newer}

  def load_or_create, do: Host.key_store().load_or_create()
  def public_key, do: Host.key_store().public_key()
  def id, do: Host.key_store().id()
  def sign(message), do: Host.key_store().sign(message)
  def decrypt(ciphertext), do: Host.key_store().decrypt(ciphertext)
  def endorsement, do: Host.key_store().endorsement()
  def put_endorsement(endorsement), do: Host.key_store().put_endorsement(endorsement)
end
