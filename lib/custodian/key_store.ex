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

  `Custodian.KeyStore.AdminDb` is the store of a node in the chat VM.
  """

  @doc """
  Makes the node key unless the store has one. Call it before the node starts:
  the other functions raise without a key.
  """
  @callback load_or_create() :: :ok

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
end
