defmodule Chat.Data.ContactReviewList.Validation do
  @moduledoc """
  Validation for contact_review_list operations: signed by the author of an existing contact
  review and bound to its origin. No moderation proofs, whatever the origin's mode.
  """

  alias Chat.Data.ContactReview, as: ContactReviewData
  alias Chat.Data.ReviewList.Validation, as: ReviewListValidation
  alias Chat.Data.Schemas.ContactReviewList
  alias Chat.Data.User.Validation, as: UserValidation

  @update_fields [:password_b64, :deleted_flag, :owner_timestamp, :sign_b64, :sign_hash]

  # --- Peer sync validation ---

  def validate_insert(entry) do
    validate(%ContactReviewList{}, Map.from_struct(entry), :insert)
  end

  def validate_update(existing, entry) do
    attrs =
      entry
      |> Map.from_struct()
      |> Map.take(@update_fields)
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    validate(existing, attrs, :update)
  end

  # --- HTTP ingestion ---

  @doc "The list owner proves possession, as for a `review_list` row."
  defdelegate allowed(operation, pop_context), to: ReviewListValidation, as: :review_list_allowed

  def validate(entry, changes, op) do
    case op do
      :insert ->
        entry
        |> ContactReviewList.create_changeset(changes)
        |> UserValidation.validate_signature()
        |> validate_bound_to_review()

      # review_hash, user_hash and origin_hash are not updatable, so the binding stands
      :update ->
        entry
        |> ContactReviewList.update_changeset(changes)
        |> UserValidation.validate_signature()
        |> UserValidation.validate_timestamp_newer_than_existing()
    end
  end

  # --- Shared helpers ---

  defp validate_bound_to_review(%{valid?: false} = changeset), do: changeset

  defp validate_bound_to_review(changeset) do
    case changeset
         |> Ecto.Changeset.get_field(:review_hash)
         |> ContactReviewData.get_contact_review() do
      nil ->
        Ecto.Changeset.add_error(changeset, :review_hash, "contact review does not exist")

      review ->
        changeset
        |> validate_matches(:user_hash, review.author_hash, "does not match the review's author")
        |> validate_matches(
          :origin_hash,
          review.origin_hash,
          "does not match the review's origin"
        )
    end
  end

  defp validate_matches(changeset, field, expected, message) do
    if Ecto.Changeset.get_field(changeset, field) == expected,
      do: changeset,
      else: Ecto.Changeset.add_error(changeset, field, message)
  end
end
