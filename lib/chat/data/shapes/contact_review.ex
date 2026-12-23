defmodule Chat.Data.Shapes.ContactReview do
  @moduledoc "Shape behaviour implementation for contact_review."

  use Chat.Data.Shapes.Shape
  use Toolbox.OriginLog

  alias Chat.Data.ContactReview, as: ContactReviewData
  alias Chat.Data.ContactReview.Validation
  alias Chat.Data.ContactReview.Versioning
  alias Chat.Data.Review.OriginGate
  alias Chat.Data.Review.Validation, as: ReviewValidation
  alias Chat.Data.Schemas.ContactReview
  alias Chat.Data.Schemas.ContactReviewVersion
  alias Chat.Data.Types.ContactReviewSignHash
  alias Chat.Pq.WriteGate
  alias EnigmaPq
  alias Phoenix.Sync.Writer

  @impl true
  def shape_name, do: :contact_review

  @impl true
  def schema_module, do: ContactReview

  @impl true
  def versions_schema, do: ContactReviewVersion

  @impl true
  def sync_required_parents(_op, %{author_hash: ah, origin_hash: oh}) do
    [{:user_card, ah}, {:origin, oh}]
  end

  @impl true
  def sync_derive_fields(%ContactReview{sign_b64: sign_b64} = review) when is_binary(sign_b64) do
    sign_hash =
      sign_b64
      |> EnigmaPq.hash()
      |> ContactReviewSignHash.from_binary()

    %{review | sign_hash: sign_hash}
  end

  def sync_derive_fields(review), do: review

  @impl true
  def sync_persist(operation, review) do
    existing = ContactReviewData.get_contact_review(review.review_hash)

    case {operation, existing} do
      {:insert, nil} ->
        review
        |> Validation.validate_insert()
        |> persist_valid(review, &ContactReviewData.upsert_contact_review/1)

      {:insert, existing} ->
        review
        |> Validation.validate_insert()
        |> persist_valid(review, fn _changeset ->
          ContactReviewData.insert_with_conflict(existing, review)
        end)

      {:update, nil} ->
        {:ok, review}

      {:update, existing} ->
        existing
        |> Validation.validate_update(review)
        |> persist_valid(review, fn _changeset ->
          ContactReviewData.update_with_versioning(existing, review)
        end)
    end
  end

  defp persist_valid(changeset, review, persist) do
    if changeset.valid? do
      persist.(changeset)
    else
      log("Invalid contact_review: #{inspect(changeset.errors)}", :warning)
      {:ok, review}
    end
  end

  @impl true
  def ingest_configure_writer(writer, user_pop_context) do
    device_gate =
      WriteGate.and_gate(&Validation.allowed(&1, user_pop_context), :contact_review,
        owner: "author_hash"
      )

    Writer.allow(writer, ContactReview,
      accept: [:insert, :update],
      check: fn operation ->
        with :ok <- device_gate.(operation) do
          OriginGate.check(operation, user_pop_context)
        end
      end,
      validate: &Validation.validate_with_versioning/3,
      insert: [
        pre_apply: fn multi, changeset, context ->
          multi
          |> Versioning.pre_apply_versioning(changeset, context)
          |> ReviewValidation.link_token_if_nonce(changeset, context, user_pop_context)
        end
      ],
      update: [
        pre_apply: &Versioning.pre_apply_versioning/3
      ]
    )
  end
end
