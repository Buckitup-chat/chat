defmodule Chat.Storage.Pg.BatchSync.KeyQueries do
  @moduledoc """
  Queries of a table by its key, which may be one field or several, for
  `Chat.Storage.Pg.BatchSync.TableSync`.
  """

  import Ecto.Query

  @doc "The keys of all rows: values, or tuples for a composite key"
  def keys(schema_module, id_field) when is_atom(id_field) do
    from(s in schema_module, select: field(s, ^id_field))
  end

  def keys(schema_module, id_fields) when is_list(id_fields) do
    case id_fields do
      [field1, field2] ->
        from(s in schema_module, select: {field(s, ^field1), field(s, ^field2)})

      [field1, field2, field3] ->
        from(s in schema_module,
          select: {field(s, ^field1), field(s, ^field2), field(s, ^field3)}
        )

      _ ->
        raise "Composite keys with #{length(id_fields)} fields not yet supported"
    end
  end

  @doc "The rows with the keys `batch_ids`"
  def rows(schema_module, id_field, batch_ids) when is_atom(id_field) do
    from(s in schema_module,
      where: field(s, ^id_field) in ^batch_ids
    )
  end

  def rows(schema_module, id_fields, batch_ids) when is_list(id_fields) do
    Enum.reduce(batch_ids, from(s in schema_module, where: false), fn id_tuple, query ->
      conditions =
        id_fields
        |> Enum.zip(Tuple.to_list(id_tuple))
        |> Enum.map(fn {field, value} ->
          dynamic([s], field(s, ^field) == ^value)
        end)
        |> Enum.reduce(&dynamic([s], ^&1 and ^&2))

      from(s in query, or_where: ^conditions)
    end)
  end
end
