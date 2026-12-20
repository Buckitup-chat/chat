defmodule Chat.Data.Review.Validation do
  @moduledoc "Signature and integrity validation for review operations."

  alias Chat.Data.Origin, as: OriginData
  alias Chat.Data.Review, as: ReviewData
  alias Chat.Data.Review.OriginGate
  alias Chat.Data.Review.Versioning
  alias Chat.Data.ReviewPublicPassword, as: PublicPasswordData
  alias Chat.Data.ReviewWriteToken, as: TokenData
  alias Chat.Data.Schemas.Review
  alias Chat.Data.Types.ReviewWriteTokenNonceHash
  alias Chat.Data.User, as: UserData
  alias Chat.Data.User.Validation, as: UserValidation
  alias EnigmaPq
  alias Phoenix.Sync.Writer
  alias Phoenix.Sync.Writer.Operation

  # --- Peer sync validation ---

  def validate_review_insert(review_struct) do
    %Review{}
    |> Review.create_changeset(Map.from_struct(review_struct))
    |> UserValidation.validate_signature()
    |> validate_origin_exists(review_struct.origin_hash)
    |> validate_tier_unchanged()
  end

  def validate_review_update(existing, review_struct) do
    attrs =
      review_struct
      |> Map.from_struct()
      |> Map.take([
        :content_b64,
        :deleted_flag,
        :parent_sign_hash,
        :owner_timestamp,
        :sign_b64,
        :sign_hash
      ])
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    existing
    |> Review.update_changeset(attrs)
    |> UserValidation.validate_signature()
    |> UserValidation.validate_timestamp_newer_than_existing()
  end

  # --- HTTP ingestion ---

  def review_allowed(operation, %{challenge: challenge, signature: signature}) do
    author_hash =
      case operation do
        %Operation{operation: :insert, changes: changes} ->
          changes["author_hash"] || changes[:author_hash]

        %Operation{operation: :update, data: data} ->
          data["author_hash"] || review_author_hash(data["review_hash"])
      end

    with %{sign_pkey: sign_pkey} <- UserData.get_card(author_hash),
         true <- EnigmaPq.verify(challenge, signature, sign_pkey) do
      :ok
    else
      _ -> {:error, "Invalid operation"}
    end
  end

  defp review_author_hash(review_hash) do
    case ReviewData.get_review(review_hash) do
      %{author_hash: ah} -> ah
      _ -> nil
    end
  end

  # --- Review gate (check phase) ---

  defdelegate check_review_gate(operation, pop_context), to: OriginGate, as: :check

  # --- HTTP ingestion with versioning ---

  def review_validate_with_versioning(review, changes, op) do
    changeset =
      case op do
        :insert ->
          origin_hash = changes["origin_hash"] || changes[:origin_hash]

          review
          |> Review.create_changeset(changes)
          |> UserValidation.validate_signature()
          |> validate_origin_exists(origin_hash)
          |> validate_tier_unchanged()

        :update ->
          review
          |> Review.update_changeset(changes)
          |> UserValidation.validate_signature()
      end

    case {op, changeset.valid?} do
      {:insert, true} ->
        Versioning.check_insert_versioning(changeset)

      {:update, true} ->
        case Ecto.Changeset.apply_action(changeset, :update) do
          {:ok, new_review} ->
            changeset
            |> validate_edit_allowed(changeset.data)
            |> check_review_update_versioning(changeset.data, new_review)

          _ ->
            changeset
        end

      _ ->
        changeset
    end
  end

  defp check_review_update_versioning(%{valid?: false} = changeset, _existing, _new_review),
    do: changeset

  defp check_review_update_versioning(changeset, existing, new_review) do
    cond do
      new_review.owner_timestamp <= existing.owner_timestamp ->
        Ecto.Changeset.add_error(changeset, :owner_timestamp, "timestamp not newer")

      new_review.parent_sign_hash != existing.sign_hash ->
        Ecto.Changeset.add_error(changeset, :parent_sign_hash, "does not match current version")

      true ->
        changeset
    end
  end

  defp validate_edit_allowed(changeset, existing) do
    with %{moderation_mode: :pre} <- OriginData.get_origin(existing.origin_hash),
         %{} <- PublicPasswordData.get_latest_for_review(existing.review_hash) do
      Ecto.Changeset.add_error(changeset, :review_hash, "editing locked after pre-moderation")
    else
      _ -> changeset
    end
  end

  def review_pre_apply_versioning(multi, changeset, context) do
    Versioning.pre_apply_versioning(multi, changeset, context)
  end

  # The gate check runs before this transaction, so the token can change between
  # check and apply (another review with the same nonce, a tombstone). The
  # conditional link decides; when no row links, the review insert rolls back.
  def link_token_if_nonce(multi, changeset, context, %{nonce: nonce}) when is_binary(nonce) do
    review_hash = Ecto.Changeset.get_field(changeset, :review_hash)
    author_hash = Ecto.Changeset.get_field(changeset, :author_hash)
    origin_hash = Ecto.Changeset.get_field(changeset, :origin_hash)
    nonce_hash = ReviewWriteTokenNonceHash.from_nonce(nonce)

    Ecto.Multi.run(multi, Writer.operation_name(context, :link_review_token), fn repo, _ ->
      case TokenData.link_to_review(repo, nonce_hash, review_hash, author_hash, origin_hash) do
        {1, _} ->
          {:ok, nonce_hash}

        {0, _} ->
          message = OriginGate.link_rejection(nonce_hash, author_hash, origin_hash)
          {:error, %Writer.Error{message: message, operation: context.operation}}
      end
    end)
  end

  def link_token_if_nonce(multi, _changeset, _context, _pop_context), do: multi

  # --- Shared helpers ---

  defp validate_origin_exists(changeset, origin_hash) when is_binary(origin_hash) do
    case OriginData.get_origin(origin_hash) do
      nil ->
        Ecto.Changeset.add_error(changeset, :origin_hash, "origin does not exist")

      _origin ->
        changeset
    end
  end

  defp validate_origin_exists(changeset, _origin_hash), do: changeset

  # A newer insert of a known review_hash only replaces the mutable fields, so a
  # different contacts_only_flag would be signed over but never stored
  defp validate_tier_unchanged(%{valid?: false} = changeset), do: changeset

  defp validate_tier_unchanged(changeset) do
    contacts_only = Ecto.Changeset.get_field(changeset, :contacts_only_flag)

    case ReviewData.get_review(Ecto.Changeset.get_field(changeset, :review_hash)) do
      %{contacts_only_flag: existing} when existing != contacts_only ->
        Ecto.Changeset.add_error(changeset, :contacts_only_flag, "cannot change")

      _ ->
        changeset
    end
  end
end
