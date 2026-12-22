defmodule Chat.ReviewBot.Identity do
  @moduledoc "Pure functions for encoding, encrypting, and verifying bot identities."

  alias EnigmaPq

  @origin_salt "buckitup/origin-bot/v1"
  @auth_token_salt "buckitup/origin-bot-auth/v1"
  @nonce_salt "buckitup/review-token-nonce/v1"
  @server_salt "buckitup/origin-bot-server/v1"
  @server_auth_token_salt "buckitup/origin-bot-server-auth/v1"
  @version 1

  def origin_salt, do: @origin_salt
  def auth_token_salt, do: @auth_token_salt
  def server_salt, do: @server_salt
  def server_auth_token_salt, do: @server_auth_token_salt

  def encode(%{sign_skey: sign_skey, crypt_skey: crypt_skey}) do
    %{
      "v" => @version,
      "sign_skey" => Base.encode64(sign_skey),
      "crypt_skey" => Base.encode64(crypt_skey)
    }
    |> Jason.encode!()
  end

  def decode(binary) when is_binary(binary) do
    with {:ok, %{"v" => 1, "sign_skey" => s, "crypt_skey" => c}} <- Jason.decode(binary),
         {:ok, sign_skey} <- Base.decode64(s),
         {:ok, crypt_skey} <- Base.decode64(c) do
      {:ok, %{sign_skey: sign_skey, crypt_skey: crypt_skey}}
    else
      {:ok, _} -> {:error, :unsupported_version}
      {:error, _} -> {:error, :invalid_json}
      :error -> {:error, :decode_failed}
    end
  end

  def wrap(identity, crypt_pkey) do
    identity
    |> encode()
    |> EnigmaPq.kem_encrypt(crypt_pkey, @origin_salt)
  end

  def unwrap(secret, encrypted, crypt_skey) do
    case EnigmaPq.kem_decrypt(secret, encrypted, crypt_skey, @origin_salt) do
      plaintext when is_binary(plaintext) -> decode(plaintext)
      _ -> {:error, :decryption_failed}
    end
  end

  def wrap_token(nil, _crypt_pkey), do: {nil, nil}

  def wrap_token(auth_token, crypt_pkey) when is_binary(auth_token) do
    EnigmaPq.kem_encrypt(auth_token, crypt_pkey, @auth_token_salt)
  end

  def unwrap_token(nil, _encrypted, _crypt_skey), do: {:ok, nil}
  def unwrap_token(_secret, nil, _crypt_skey), do: {:ok, nil}

  def unwrap_token(secret, encrypted, crypt_skey) do
    case EnigmaPq.kem_decrypt(secret, encrypted, crypt_skey, @auth_token_salt) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      _ -> {:error, :decryption_failed}
    end
  end

  @doc """
  Seals a bot's identity and auth token for the server's PQ identity, as its origin
  sends them to `POST /r/api/bot/start` and as `AdminDb` keeps them.
  """
  def seal_for_server(identity, auth_token, server_crypt_pkey) do
    {secret, encrypted} =
      identity |> encode() |> EnigmaPq.kem_encrypt(server_crypt_pkey, @server_salt)

    {token_secret, encrypted_token} =
      case auth_token do
        nil -> {nil, nil}
        token -> EnigmaPq.kem_encrypt(token, server_crypt_pkey, @server_auth_token_salt)
      end

    %{
      secret: secret,
      encrypted_identity: encrypted,
      auth_token_secret: token_secret,
      encrypted_auth_token: encrypted_token
    }
  end

  @doc "Opens `seal_for_server/3`: `{:ok, identity, auth_token}` or `{:error, :invalid_identity}`."
  def open_sealed(%{secret: secret, encrypted_identity: encrypted} = sealed, server_crypt_skey) do
    with {:ok, plaintext} <- kem_open(secret, encrypted, server_crypt_skey, @server_salt),
         {:ok, identity} <- decode(plaintext),
         {:ok, auth_token} <- open_sealed_token(sealed, server_crypt_skey) do
      {:ok, identity, auth_token}
    else
      _ -> {:error, :invalid_identity}
    end
  end

  defp open_sealed_token(%{auth_token_secret: nil, encrypted_auth_token: nil}, _skey),
    do: {:ok, nil}

  defp open_sealed_token(%{auth_token_secret: secret, encrypted_auth_token: encrypted}, skey),
    do: kem_open(secret, encrypted, skey, @server_auth_token_salt)

  # Malformed ciphertext (sent by a client) makes the KEM raise
  defp kem_open(secret, encrypted, skey, salt) do
    case EnigmaPq.kem_decrypt(secret, encrypted, skey, salt) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def re_wrap_token(auth_token, existing_secret, crypt_skey) do
    shared_secret = EnigmaPq.decapsulate_secret(existing_secret, crypt_skey)
    wrap_key = EnigmaPq.hkdf_derive(shared_secret, @auth_token_salt, "wrap")
    EnigmaPq.aes_gcm_encrypt(auth_token, wrap_key)
  end

  # Symmetric on purpose: the bot both writes and reads `nonce_enc_b64`, so a KEM
  # wrap (as in `wrap_token/2`) would only add a 1568-byte ciphertext per row.
  def wrap_nonce(nonce, crypt_skey) when is_binary(nonce) do
    EnigmaPq.aes_gcm_encrypt(nonce, nonce_key(crypt_skey))
  end

  def unwrap_nonce(nonce_enc, crypt_skey) do
    case EnigmaPq.aes_gcm_decrypt(nonce_enc, nonce_key(crypt_skey)) do
      nonce when is_binary(nonce) -> {:ok, nonce}
      _ -> {:error, :decryption_failed}
    end
  end

  # Derived from the exact `crypt_skey` bytes `encode/1` stores; changing that
  # format makes every stored `nonce_enc_b64` undecryptable.
  def nonce_key(crypt_skey), do: EnigmaPq.hkdf_derive(crypt_skey, @nonce_salt, "nonce")

  # Both halves: a signature for `sign_pkey`, a KEM round trip through `crypt_pkey`
  def matches_card?(identity, user_card) do
    probe = :crypto.strong_rand_bytes(32)
    signature = EnigmaPq.sign(probe, identity.sign_skey)
    {secret, encrypted} = EnigmaPq.kem_encrypt(probe, user_card.crypt_pkey, @origin_salt)

    EnigmaPq.verify(probe, signature, user_card.sign_pkey) and
      EnigmaPq.kem_decrypt(secret, encrypted, identity.crypt_skey, @origin_salt) == probe
  end
end
