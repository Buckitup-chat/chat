defmodule ChatWeb.DeviceIdentityController do
  @moduledoc "Returns the device identity: device_id, sync_bot, key_witness_bot and admin user hashes and public keys (sync_bot also its signed crypt_pkey)."

  use ChatWeb, :controller

  alias Chat.DeviceId
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Pq.OwnerBootstrap
  alias Chat.Pq.ServerIdentity

  def show(conn, _params) do
    json(conn, %{
      device_id: DeviceId.id(),
      sync_bot: sync_bot_identity(),
      key_witness_bot: key_witness_bot_identity(),
      admin: admin_identity()
    })
  end

  # crypt_pkey seals secrets for this server (review bot start); signed by sign_pkey,
  # whose hash is user_hash, so a client can check it belongs to the server
  defp sync_bot_identity do
    %{sign_pkey: sign_pkey, sign_skey: sign_skey, crypt_pkey: crypt_pkey} = ServerIdentity.get()

    %{
      user_hash: ServerIdentity.user_hash(),
      sign_pkey: Base.encode64(sign_pkey, padding: false),
      crypt_pkey: Base.encode64(crypt_pkey, padding: false),
      crypt_pkey_sign_b64: crypt_pkey |> EnigmaPq.sign(sign_skey) |> Base.encode64(padding: false)
    }
  catch
    :exit, _ -> nil
  end

  # Clients know this server's recovery alerts by this user_hash, not by the card's name
  defp key_witness_bot_identity do
    KeyWitnessBot.public()
  catch
    :exit, _ -> nil
  end

  defp admin_identity do
    case OwnerBootstrap.owner() do
      %{user_hash: user_hash, sign_pkey: sign_pkey} ->
        %{
          user_hash: user_hash,
          sign_pkey: Base.encode64(sign_pkey, padding: false)
        }

      _ ->
        nil
    end
  end
end
