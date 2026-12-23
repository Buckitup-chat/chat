defmodule Chat.Test.TokenBinderHelpers do
  @moduledoc "Token create/bind calls and vouch/token row checks for `TokenBinder` tests."

  import Ecto.Query

  import Chat.Test.ReviewBotFixtures, only: [upsert_vouch!: 4]

  alias Chat.Data.Schemas.ReviewWriteToken
  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.Types.OriginOrderHash
  alias Chat.Data.Types.ReviewWriteTokenNonceHash
  alias Chat.Data.User
  alias Chat.Data.VouchToken, as: VouchTokenData
  alias Chat.DeviceId
  alias Chat.Repo
  alias Chat.ReviewBot.TokenBinder
  alias Chat.ReviewBot.TokenCreator

  def create!(ctx, order_hash \\ nil) do
    {:ok, nonce} = TokenCreator.create(ctx.bot_hash, order_hash)
    nonce
  end

  def bind(_ctx, nonce, reviewer) do
    reviewer_hash = User.extract_pq_card(reviewer).user_hash
    TokenBinder.bind(nonce, reviewer_hash, pop(reviewer))
  end

  def pop(identity) do
    challenge = :crypto.strong_rand_bytes(32)
    %{challenge: challenge, signature: EnigmaPq.sign(challenge, identity.sign_skey)}
  end

  def order_hash, do: 64 |> :crypto.strong_rand_bytes() |> OriginOrderHash.from_binary()

  def hash(nonce), do: ReviewWriteTokenNonceHash.from_nonce(nonce)

  def token(nonce), do: Repo.get!(ReviewWriteToken, hash(nonce))

  def update_token!(nonce, set) do
    from(t in ReviewWriteToken, where: t.nonce_hash == ^hash(nonce))
    |> Repo.update_all(set: set)
  end

  def device_kind(shape), do: "device.#{DeviceId.id()}.storage.write.#{shape}"

  def broad_vouch!(ctx) do
    kind = "device.#{DeviceId.id()}.storage.write"
    upsert_vouch!(ctx.owner, ctx.owner_card.user_hash, ctx.bot_hash, kind)
  end

  def tombstone_vouches!(subject_hash, kind_like) do
    from(v in VouchToken, where: v.subject_hash == ^subject_hash and like(v.kind, ^kind_like))
    |> Repo.update_all(set: [deleted_flag: true])
  end

  def delete_vouches!(subject_hash, kind_like) do
    from(v in VouchToken, where: v.subject_hash == ^subject_hash and like(v.kind, ^kind_like))
    |> Repo.delete_all()
  end

  def bind_vouch?(ctx, nonce, user_hash) do
    kind = "origins.#{ctx.origin_hash}.reviews.write.#{hash(nonce)}"
    live_vouch?(kind, ctx.bot_hash, user_hash)
  end

  def guest_vouch?(ctx, shape, user_hash),
    do: live_vouch?(device_kind(shape), ctx.bot_hash, user_hash)

  def device_vouch_count(ctx, user_hash) do
    from(v in VouchToken,
      where:
        v.issuer_hash == ^ctx.bot_hash and v.subject_hash == ^user_hash and
          like(v.kind, "device.%")
    )
    |> Repo.aggregate(:count)
  end

  defp live_vouch?(kind, issuer_hash, subject_hash) do
    match?(
      %{deleted_flag: false},
      VouchTokenData.get_vouch_token(kind, issuer_hash, subject_hash)
    )
  end
end
