defmodule Chat.Test.RecoveryWitnessFixtures do
  @moduledoc """
  The owner's vouches for the KeyWitnessBot, stored as ingest stores them. A
  node needs them to run (`Chat.Recovery.Node.Witness`).
  """

  import Chat.Test.ReviewFixtures, only: [sign_with_key: 2]

  alias Chat.Data.Schemas.UserCard
  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.User
  alias Chat.Data.VouchToken, as: VouchTokenData
  alias Chat.DeviceId
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Recovery.Node.Witness

  @doc "`owner` vouches for the bot to write `shapes`, and the server has noticed"
  def vouch_for_witness(owner, shapes \\ KeyWitnessBot.shapes()),
    do: store_vouches(owner, shapes, false)

  @doc "`owner` revokes the vouches for `shapes`, and the server has noticed"
  def revoke_witness(owner, shapes \\ KeyWitnessBot.shapes()),
    do: store_vouches(owner, shapes, true)

  @doc "Signs and stores `issuer`'s vouch, or its tombstone, of `kind` for the bot"
  def store_vouch(issuer, kind, deleted_flag \\ false) do
    :ok = store_card(issuer)
    :ok = KeyWitnessBot.Card.store()

    {:ok, _} =
      %VouchToken{
        kind: kind,
        issuer_hash: issuer.user_hash,
        subject_hash: KeyWitnessBot.user_hash(),
        owner_timestamp: System.unique_integer([:positive, :monotonic]),
        deleted_flag: deleted_flag
      }
      |> sign_with_key(issuer.sign_skey)
      |> Map.from_struct()
      |> then(&VouchToken.create_changeset(%VouchToken{}, &1))
      |> VouchTokenData.upsert_vouch_token()
  end

  def write_scope(shape), do: "device.#{DeviceId.id()}.storage.write.#{shape}"

  # Written directly: ingest would make the first account the device owner
  def store_card(identity) do
    card = User.extract_pq_card(identity)

    {:ok, _} =
      %UserCard{} |> UserCard.create_changeset(Map.from_struct(card)) |> User.upsert_card()

    :ok
  end

  defp store_vouches(owner, shapes, deleted_flag) do
    Enum.each(shapes, &store_vouch(owner, write_scope(&1), deleted_flag))
    Witness.refresh()

    :ok
  end
end
