defmodule Chat.Data.Shapes.ContactReviewList do
  @moduledoc "Shape behaviour implementation for contact_review_list."

  alias Chat.Data.ContactReviewList, as: ContactReviewListData
  alias Chat.Data.ContactReviewList.Validation
  alias Chat.Data.Schemas.ContactReviewList
  alias Chat.Data.Types.ContactReviewListSignHash
  alias Chat.Pq.WriteGate
  alias EnigmaPq
  alias Phoenix.Sync.Writer

  use Chat.Data.Shapes.Shape,
    persist: [
      upsert: &ContactReviewListData.upsert_entry/1,
      get: &ContactReviewListData.get_entry/2,
      lookup_key: [:user_hash, :review_hash],
      validate_insert: &Validation.validate_insert/1,
      validate_update: &Validation.validate_update/2
    ]

  use Toolbox.OriginLog

  @impl true
  def shape_name, do: :contact_review_list

  @impl true
  def schema_module, do: ContactReviewList

  @impl true
  def sync_required_parents(_op, %{user_hash: uh, review_hash: rh}) do
    [{:user_card, uh}, {:contact_review, rh}]
  end

  @impl true
  def sync_derive_fields(%ContactReviewList{sign_b64: sign_b64} = entry)
      when is_binary(sign_b64) do
    sign_hash =
      sign_b64
      |> EnigmaPq.hash()
      |> ContactReviewListSignHash.from_binary()

    %{entry | sign_hash: sign_hash}
  end

  def sync_derive_fields(entry), do: entry

  @impl true
  def ingest_configure_writer(writer, user_pop_context) do
    Writer.allow(writer, ContactReviewList,
      accept: [:insert, :update],
      check: WriteGate.and_gate(&Validation.allowed(&1, user_pop_context), :contact_review_list),
      validate: &Validation.validate/3
    )
  end
end
