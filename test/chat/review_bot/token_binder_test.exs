defmodule Chat.ReviewBot.TokenBinderTest do
  @moduledoc """
  `TokenBinder.bind/3` against a running bot and the real Writer: bind rules
  for order-linked tokens, reusable roots and their bound copies.
  """
  use ChatWeb.DataCase, async: false

  import Chat.Test.ReadGateHelpers, only: [identity_with_card: 1]

  import Chat.Test.ReviewBotFixtures,
    only: [setup_origin_with_bot: 0, start_bot!: 1, start_bot_registry!: 0]

  import Chat.Test.TokenBinderHelpers
  import Ecto.Query

  alias Chat.Data.Schemas.ReviewWriteToken
  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.VouchToken, as: VouchTokenData
  alias Chat.DeviceId
  alias Chat.Repo

  setup do
    :ets.delete_all_objects(:buckitup_deferred_records)
    start_bot_registry!()
    ctx = setup_origin_with_bot()
    start_bot!(ctx)
    ctx
  end

  describe "order-linked token" do
    test "first bind sets user_hash and issues origin + device vouches", ctx do
      nonce = create!(ctx, order_hash())

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)

      assert %{user_hash: user_hash} = token(nonce)
      assert user_hash == ctx.reviewer_card.user_hash
      assert bind_vouch?(ctx, nonce, ctx.reviewer_card.user_hash)
      assert device_vouch_count(ctx, ctx.reviewer_card.user_hash) == 12
    end

    test "vouches a guest's shapes: messages, vault, review list", ctx do
      {:ok, _nonce} = bind(ctx, create!(ctx, order_hash()), ctx.reviewer)

      for shape <-
            ~w(dialog_keys dialog_messages dialog_message_receipts dialog_message_reactions file file_chunk user_storage review_list) do
        kind = "device.#{DeviceId.id()}.storage.write.#{shape}"

        assert %{deleted_flag: false} =
                 VouchTokenData.get_vouch_token(kind, ctx.bot_hash, ctx.reviewer_card.user_hash),
               shape
      end
    end

    test "same user binding twice is idempotent and adds no rows", ctx do
      nonce = create!(ctx, order_hash())
      {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      counts = row_counts()

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      assert row_counts() == counts
    end

    test "another user is refused with token_already_bound", ctx do
      nonce = create!(ctx, order_hash())
      {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      {other, other_card} = identity_with_card("Other")
      counts = row_counts()

      assert {:error, :token_already_bound} = bind(ctx, nonce, other)
      assert token(nonce).user_hash == ctx.reviewer_card.user_hash
      refute bind_vouch?(ctx, nonce, other_card.user_hash)
      assert row_counts() == counts
    end
  end

  describe "reusable token" do
    test "bind mints one copy, the root stays unbound", ctx do
      root = create!(ctx)

      assert {:ok, copy} = bind(ctx, root, ctx.reviewer)
      refute copy == root

      assert %{user_hash: nil, parent_nonce_hash: nil} = token(root)
      assert %{parent_nonce_hash: parent, user_hash: user_hash} = token(copy)
      assert parent == hash(root)
      assert user_hash == ctx.reviewer_card.user_hash
      assert bind_vouch?(ctx, copy, ctx.reviewer_card.user_hash)
    end

    test "same user binding twice gets the same copy and adds no rows", ctx do
      root = create!(ctx)
      {:ok, copy} = bind(ctx, root, ctx.reviewer)
      counts = row_counts()

      assert {:ok, ^copy} = bind(ctx, root, ctx.reviewer)
      assert row_counts() == counts
    end

    test "each user gets an own copy", ctx do
      root = create!(ctx)
      {other, other_card} = identity_with_card("Other")

      {:ok, copy} = bind(ctx, root, ctx.reviewer)
      assert {:ok, other_copy} = bind(ctx, root, other)
      refute other_copy == copy
      assert token(other_copy).user_hash == other_card.user_hash
    end

    test "binding a bound copy is refused with token_not_invitation", ctx do
      {:ok, copy} = bind(ctx, create!(ctx), ctx.reviewer)
      {other, _card} = identity_with_card("Other")
      counts = row_counts()

      assert {:error, :token_not_invitation} = bind(ctx, copy, other)
      assert {:error, :token_not_invitation} = bind(ctx, copy, ctx.reviewer)
      assert row_counts() == counts
    end
  end

  describe "concurrent binds" do
    test "same user racing on a reusable root gets one copy", ctx do
      root = create!(ctx)

      copies =
        1..5
        |> Task.async_stream(fn _ -> bind(ctx, root, ctx.reviewer) end, max_concurrency: 5)
        |> Enum.map(fn {:ok, {:ok, copy}} -> copy end)

      assert [_single] = Enum.uniq(copies)
      assert copy_count(root) == 1
    end

    test "two users racing on an order-linked token bind it once", ctx do
      nonce = create!(ctx, order_hash())
      {other, _card} = identity_with_card("Other")

      results =
        [ctx.reviewer, other]
        |> Task.async_stream(&bind(ctx, nonce, &1), max_concurrency: 2)
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.sort(results) == Enum.sort([{:ok, nonce}, {:error, :token_already_bound}])
    end
  end

  describe "reviewer binding several tokens" do
    test "reuses device vouches across tokens", ctx do
      {:ok, _copy} = bind(ctx, create!(ctx), ctx.reviewer)
      nonce = create!(ctx, order_hash())

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      assert {:ok, _copy} = bind(ctx, create!(ctx), ctx.reviewer)
      assert device_vouch_count(ctx, ctx.reviewer_card.user_hash) == 12
    end
  end

  describe "binding again" do
    # A guest bound before a shape joined the guest set gets its vouch on the next bind
    test "an order-linked guest gets the device vouches it lacks", ctx do
      nonce = create!(ctx, order_hash())
      {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      drop_guest_vouch!(ctx, :user_storage)

      assert {:ok, ^nonce} = bind(ctx, nonce, ctx.reviewer)
      assert guest_vouch?(ctx, :user_storage, ctx.reviewer_card.user_hash)
    end

    test "a reusable copy's guest gets the device vouches it lacks", ctx do
      root = create!(ctx)
      {:ok, copy} = bind(ctx, root, ctx.reviewer)
      drop_guest_vouch!(ctx, :file)

      assert {:ok, ^copy} = bind(ctx, root, ctx.reviewer)
      assert guest_vouch?(ctx, :file, ctx.reviewer_card.user_hash)
    end
  end

  defp drop_guest_vouch!(ctx, shape) do
    from(v in VouchToken,
      where: v.kind == ^device_kind(shape) and v.subject_hash == ^ctx.reviewer_card.user_hash
    )
    |> Repo.delete_all()
  end

  defp copy_count(root) do
    from(t in ReviewWriteToken, where: t.parent_nonce_hash == ^hash(root))
    |> Repo.aggregate(:count)
  end

  defp row_counts do
    {Repo.aggregate(ReviewWriteToken, :count), Repo.aggregate(VouchToken, :count)}
  end
end
