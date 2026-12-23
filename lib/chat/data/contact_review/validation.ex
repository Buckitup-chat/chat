defmodule Chat.Data.ContactReview.Validation do
  @moduledoc """
  Signature and integrity validation for contact review operations.

  Admission is the same as for a `review` (`OriginGate`, write tokens). There is no
  moderation, so an edit is never locked.
  """

  alias Chat.Data.ContactReview, as: ContactReviewData
  alias Chat.Data.ContactReview.Versioning
  alias Chat.Data.Origin, as: OriginData
  alias Chat.Data.Schemas.ContactReview
  alias Chat.Data.User, as: UserData
  alias Chat.Data.User.Validation, as: UserValidation
  alias EnigmaPq
  alias Phoenix.Sync.Writer.Operation

  @update_fields [
    :content_b64,
    :deleted_flag,
    :parent_sign_hash,
    :owner_timestamp,
    :sign_b64,
    :sign_hash
  ]

  # --- Peer sync validation ---

  def validate_insert(review) do
    insert_changeset(%ContactReview{}, Map.from_struct(review))
  end

  def validate_update(existing, review) do
    attrs =
      review
      |> Map.from_struct()
      |> Map.take(@update_fields)
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    existing
    |> ContactReview.update_changeset(attrs)
    |> UserValidation.validate_signature()
    |> UserValidation.validate_timestamp_newer_than_existing()
  end

  # --- HTTP ingestion ---

  def allowed(operation, %{challenge: challenge, signature: signature}) do
    with %{sign_pkey: sign_pkey} <- operation |> author_hash() |> UserData.get_card(),
         true <- EnigmaPq.verify(challenge, signature, sign_pkey) do
      :ok
    else
      _ -> {:error, "Invalid operation"}
    end
  end

  def validate_with_versioning(review, changes, op) do
    case op do
      :insert ->
        review
        |> insert_changeset(changes)
        |> then_if_valid(&Versioning.check_insert_versioning/1)

      :update ->
        review
        |> ContactReview.update_changeset(changes)
        |> UserValidation.validate_signature()
        |> then_if_valid(&UserValidation.validate_timestamp_newer_than_existing/1)
        |> then_if_valid(&validate_parent_is_current/1)
    end
  end

  # --- Shared helpers ---

  defp insert_changeset(review, attrs) do
    review
    |> ContactReview.create_changeset(attrs)
    |> UserValidation.validate_signature()
    |> then_if_valid(&validate_origin_exists/1)
    |> then_if_valid(&validate_same_author_and_origin/1)
  end

  defp author_hash(operation) do
    case operation do
      %Operation{operation: :insert, changes: changes} ->
        changes["author_hash"] || changes[:author_hash]

      # `original` is what the client says; the stored row knows its author
      %Operation{operation: :update, data: %{"review_hash" => review_hash}} ->
        review_hash |> ContactReviewData.get_contact_review() |> then(&(&1 && &1.author_hash))
    end
  end

  defp validate_origin_exists(changeset) do
    case changeset |> Ecto.Changeset.get_field(:origin_hash) |> OriginData.get_origin() do
      nil -> Ecto.Changeset.add_error(changeset, :origin_hash, "origin does not exist")
      _origin -> changeset
    end
  end

  # A newer insert of a known review_hash replaces only the mutable fields, so the
  # stored author and origin would end up under a signature made over other ones
  defp validate_same_author_and_origin(changeset) do
    case changeset
         |> Ecto.Changeset.get_field(:review_hash)
         |> ContactReviewData.get_contact_review() do
      nil ->
        changeset

      existing ->
        Enum.reduce([:author_hash, :origin_hash], changeset, &same_field(&2, existing, &1))
    end
  end

  defp same_field(changeset, existing, field) do
    if Ecto.Changeset.get_field(changeset, field) == Map.fetch!(existing, field),
      do: changeset,
      else: Ecto.Changeset.add_error(changeset, field, "cannot change")
  end

  defp validate_parent_is_current(changeset) do
    if Ecto.Changeset.get_field(changeset, :parent_sign_hash) == changeset.data.sign_hash,
      do: changeset,
      else:
        Ecto.Changeset.add_error(changeset, :parent_sign_hash, "does not match current version")
  end

  defp then_if_valid(changeset, fun),
    do: if(changeset.valid?, do: fun.(changeset), else: changeset)
end
