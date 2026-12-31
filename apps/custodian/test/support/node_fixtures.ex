defmodule Custodian.Test.NodeFixtures do
  @moduledoc """
  A node's accounts, endorsements and nonces in tests. Works on whatever
  `Custodian.Host` is set, so the host's own tests use it too.
  """

  alias Custodian.Api
  alias Custodian.Descriptor
  alias Custodian.Host
  alias Custodian.Runner

  @doc "A user's keys and `user_hash`"
  def create_account do
    identity = EnigmaPq.generate_identity()
    user_hash = "u_" <> (identity.sign_pkey |> EnigmaPq.hash() |> Base.encode16(case: :lower))

    Map.put(identity, :user_hash, user_hash)
  end

  @doc "The body `account`'s client posts after it got `draft`. `signed` replaces what it signs."
  def endorsement(account, draft, posted \\ %{}, signed \\ %{}) do
    fields =
      %{
        id: draft.id,
        chain: draft.chain,
        contract: draft.contract,
        operator: account.user_hash,
        urls: ["https://node.example/recovery/node"],
        issued_at: 1_791_200_000
      }
      |> Map.merge(posted)

    signature =
      fields
      |> Map.merge(signed)
      |> Descriptor.signed_bytes()
      |> EnigmaPq.sign(account.sign_skey)

    %{
      "operator" => fields.operator,
      "urls" => fields.urls,
      "issued_at" => fields.issued_at,
      "operator_sig" => Base.encode64(signature)
    }
  end

  @doc "Returns once the node, if one was started, has checked its store"
  def await_node do
    # Each answers after the start, or the check, that it has queued
    for name <- [Runner, Api], pid = Process.whereis(name), do: :sys.get_state(pid)
  end

  @doc "Marks the store as written by a node of another version"
  def set_store_format(format),
    do: Host.repo().query!("UPDATE recovery_node_meta SET store_format = $1", [format])

  @doc """
  Puts a share in the store as an older node did (store format 1), so it names
  no node key: `share_ecies` promoted for `owner`.
  """
  def insert_share(secret_id, share_ecies, owner) do
    Host.repo().query!(
      """
      INSERT INTO recovery_node_shares
        (secret_id, state, depositor, version, share_ecies, inserted_at)
      VALUES ($1, 'promoted', $2, 1, $3, now())
      """,
      [secret_id, owner, share_ecies]
    )
  end

  @doc "A fresh nonce signed now, for `Custodian.Store.put/5` and `stage/5`"
  def fresh_nonce,
    do: {"t" <> Integer.to_string(System.unique_integer([:positive])), Host.now_unix()}
end
