defmodule Chat.Data.Shapes do
  @moduledoc "Registry of Replication and Electric synced shape behaviour modules"

  # order matters
  # UserCard first — it is the FK parent for VouchToken, DialogKeys, File, FileChunk, UserStorage
  @shapes [
    Chat.Data.Shapes.UserCard,
    Chat.Data.Shapes.VouchToken,
    Chat.Data.Shapes.UserStorage,
    Chat.Data.Shapes.DialogKeys,
    Chat.Data.Shapes.DialogMessages,
    Chat.Data.Shapes.DialogMessageReactions,
    Chat.Data.Shapes.DialogMessageReceipts,
    Chat.Data.Shapes.File,
    Chat.Data.Shapes.FileChunk,
    Chat.Data.Shapes.Origin,
    Chat.Data.Shapes.OriginSetting,
    Chat.Data.Shapes.OriginBot,
    Chat.Data.Shapes.Review,
    Chat.Data.Shapes.ReviewPublicPasswords,
    Chat.Data.Shapes.ReviewPostRight,
    Chat.Data.Shapes.ReviewRevokeRight,
    Chat.Data.Shapes.ReviewPasswordCandidate,
    Chat.Data.Shapes.ReviewPostRightCandidate,
    Chat.Data.Shapes.ReviewRevokeRightCandidate,
    Chat.Data.Shapes.ReviewList,
    Chat.Data.Shapes.ContactReview,
    Chat.Data.Shapes.ContactReviewList,
    Chat.Data.Shapes.ReviewWriteToken
  ]

  @not_syncable [
    Chat.Data.Shapes.ReviewPasswordCandidate,
    Chat.Data.Shapes.ReviewPostRightCandidate,
    Chat.Data.Shapes.ReviewRevokeRightCandidate
  ]

  @syncable @shapes -- @not_syncable

  # Ingest-only: served by /ingest, never by /shapes (holds plaintext review passwords)
  @not_readable [
    Chat.Data.Shapes.ReviewPasswordCandidate
  ]

  @readable @shapes -- @not_readable

  @table_shape_names @shapes
                     |> Enum.flat_map(fn shape ->
                       [shape.schema_module() | List.wrap(shape.versions_schema())]
                       |> Enum.map(&{&1.__schema__(:source), shape.shape_name()})
                     end)
                     |> Map.new()

  def all, do: @shapes

  @doc "Tables (main and versions) a client may read through `/shapes`."
  def readable_tables do
    @readable
    |> Enum.flat_map(&[&1.schema_module() | List.wrap(&1.versions_schema())])
    |> Enum.map(& &1.__schema__(:source))
  end

  def by_name(name) when is_binary(name),
    do: Enum.find(@shapes, &(Atom.to_string(&1.shape_name()) == name))

  def by_name(name), do: Enum.find(@shapes, &(&1.shape_name() == name))

  def by_schema(mod), do: Enum.find(@shapes, &(&1.schema_module() == mod))

  def shape_names, do: Enum.map(@shapes, & &1.shape_name())

  def sync_shape_names, do: Enum.map(@syncable, & &1.shape_name())

  def sync_schemas do
    @syncable
    |> Enum.flat_map(fn shape ->
      List.wrap(shape.versions_schema()) ++ [shape.schema_module()]
    end)
  end

  def primary_key(schema_module) do
    schema_module.__schema__(:primary_key)
  end

  def sync_tables do
    sync_schemas()
    |> Enum.map(& &1.__schema__(:source))
  end

  @doc "Shape name owning `table`, as its main table or its versions table. `nil` if none."
  def shape_name_for_table(table), do: Map.get(@table_shape_names, table)

  def module_for_table([_schema, table]), do: module_for_table(table)

  def module_for_table(table) when is_binary(table) do
    case Enum.find(@shapes, fn shape -> shape.schema_module().__schema__(:source) == table end) do
      nil -> :error
      shape -> {:ok, shape}
    end
  end
end
