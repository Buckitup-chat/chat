defmodule Chat.Pq.KeyWitnessBot.Dialog do
  @moduledoc """
  Sends a text from `Chat.Pq.KeyWitnessBot` to a user as an ordinary dialog
  message (`pq_dialogs`): end-to-end encrypted, signed by the bot and written
  through `Chat.Pq.Ingest`, write gate included. Dialog sync carries it on.

  Send only: what the user writes back is never read.
  """

  alias Chat.Challenge
  alias Chat.Data.Dialog
  alias Chat.Data.Integrity
  alias Chat.Data.Schemas.DialogKey
  alias Chat.Data.Schemas.DialogMessage
  alias Chat.Data.Types.DialogHash
  alias Chat.Data.Types.DialogMessageSignHash
  alias Chat.Data.User
  alias Chat.Pq.Ingest
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Pq.KeyWitnessBot.Card
  alias Chat.TimeKeeper

  @doc """
  Sends `text` to the user `peer_hash`, whose card must be on this server, as
  the message `message_id`. One already stored is not sent again.
  """
  @spec send_text(String.t(), String.t(), String.t()) :: :ok | {:error, term()}
  def send_text(peer_hash, text, message_id) do
    if Dialog.get_message(message_id),
      do: :ok,
      else: write_message(peer_hash, text, message_id)
  end

  defp write_message(peer_hash, text, message_id) do
    with %{} = peer <- User.get_card(peer_hash) || {:error, :unknown_user},
         :ok <- Card.store(),
         message_key = KeyWitnessBot.message_key(peer_hash),
         :ok <- publish_key(peer, message_key) do
      peer_hash
      |> message(text, message_id, message_key)
      |> ingest("dialog_messages")
    end
  end

  # Apart from the message, and before it: a message is refused until its
  # sender's key is stored
  defp publish_key(peer, message_key) do
    if key_published?(peer) do
      :ok
    else
      result = peer |> dialog_key(message_key) |> ingest("dialog_keys")

      # Of two first messages at once the later one's key is a duplicate. The
      # key wrapped in it is the same: it is derived, not generated.
      if result == :ok or key_published?(peer), do: :ok, else: result
    end
  end

  defp key_published?(peer) do
    sender_hash = KeyWitnessBot.user_hash()

    sender_hash
    |> DialogHash.for_pair(peer.user_hash)
    |> Dialog.get_dialog_key(sender_hash)
    |> is_struct(DialogKey)
  end

  defp dialog_key(peer, message_key) do
    sender_hash = KeyWitnessBot.user_hash()
    {kem_ciphertext, wrapped_key} = wrap(message_key, peer.crypt_pkey)

    sign(%DialogKey{
      dialog_hash: DialogHash.for_pair(sender_hash, peer.user_hash),
      sender_hash: sender_hash,
      peer_hash: peer.user_hash,
      peer_kem_wrap_key_b64: kem_ciphertext,
      peer_wrapped_msg_key_b64: wrapped_key,
      owner_timestamp: TimeKeeper.now_unix(),
      deleted_flag: false
    })
  end

  defp wrap(message_key, crypt_pkey) do
    {shared_secret, kem_ciphertext} = EnigmaPq.encapsulate_secret(crypt_pkey)
    wrap_key = EnigmaPq.hkdf_derive(shared_secret, "buckitup/dialog-wrap/v1", "wrap")

    {kem_ciphertext, EnigmaPq.aes_gcm_encrypt(message_key, wrap_key)}
  end

  defp message(peer_hash, text, message_id, message_key) do
    sender_hash = KeyWitnessBot.user_hash()

    %DialogMessage{
      message_id: message_id,
      dialog_hash: DialogHash.for_pair(sender_hash, peer_hash),
      sender_hash: sender_hash,
      content_b64: text |> Jason.encode!() |> EnigmaPq.aes_gcm_encrypt(message_key),
      deleted_flag: false,
      # No message observed: the bot reads none
      refs_map_b64: EnigmaPq.aes_gcm_encrypt("{}", message_key),
      parent_sign_hash: nil,
      owner_timestamp: TimeKeeper.now_unix()
    }
    |> sign()
    |> then(&%{&1 | sign_hash: sign_hash(&1.sign_b64)})
  end

  defp sign(row),
    do: %{row | sign_b64: row |> Integrity.signature_payload() |> KeyWitnessBot.sign()}

  defp sign_hash(sign_b64),
    do: sign_b64 |> EnigmaPq.hash() |> DialogMessageSignHash.from_binary()

  defp ingest(row, relation) do
    mutation = %{
      "type" => "insert",
      "modified" => row |> Map.from_struct() |> Map.delete(:__meta__) |> Map.new(&to_wire/1),
      "syncMetadata" => %{"relation" => relation}
    }

    case Ingest.apply([mutation], pop()) do
      {:ok, _txid, _changes} -> :ok
      {:error, reason} -> {:error, reason}
      # The errors alone: a changeset would fill the log with its blobs
      {:error, _step, %Ecto.Changeset{errors: errors}, _changes} -> {:error, errors}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  defp to_wire({field, value}), do: {Atom.to_string(field), value}

  defp pop do
    {_id, challenge} = Challenge.store()

    %{challenge: challenge, signature: KeyWitnessBot.sign(challenge)}
  end
end
