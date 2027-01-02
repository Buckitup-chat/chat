defmodule Chat.Storage.Pg.BatchSync.TableSync do
  @moduledoc """
  Table-level synchronization operations.
  Handles diffing, batch copying, and conflict resolution for individual Ecto
  schema tables. Its queries by key are in `Chat.Storage.Pg.BatchSync.KeyQueries`.
  """

  use Toolbox.OriginLog

  import Ecto.Query

  alias Chat.Storage.Pg.BatchSync.KeyQueries

  # Faults of single rows: the others of their batch can still be copied
  @row_faults [
    :foreign_key_violation,
    :check_violation,
    :unique_violation,
    :not_null_violation
  ]

  @doc """
  Syncs a single table. Returns one of:

  - `{:ok, count}` — all missing rows were copied
  - `{:partial, count, reason}` — some rows were skipped because Postgres rejected
    them (constraint/data error); `count` is the number actually copied. The caller
    should keep syncing other tables. After a constraint error only the rejected rows
    are skipped, after any other one their whole batch.
  - `{:abort, reason}` — the sync cannot make progress (connection lost, repo
    unavailable, …); the caller should stop.
  """
  def sync_table(source_repo, target_repo, schema_module, batch_size, config) do
    missing_ids = missing_ids(source_repo, target_repo, schema_module, config)
    missing_count = MapSet.size(missing_ids)

    if missing_count == 0 do
      log("no missing rows for #{inspect(schema_module)}", :debug)
      {:ok, 0}
    else
      log(
        "syncing #{missing_count} missing rows for #{inspect(schema_module)}",
        :info
      )

      copy_missing_batches(
        source_repo,
        target_repo,
        schema_module,
        missing_ids,
        batch_size,
        config
      )
    end
  rescue
    e in Postgrex.Error ->
      log(
        "exception during sync schema=#{inspect(schema_module)} error=#{inspect(e)}",
        :error
      )

      if match?(%Postgrex.Error{postgres: %{}}, e) do
        {:partial, 0, e}
      else
        {:abort, e}
      end

    e ->
      log(
        "connection error during sync schema=#{inspect(schema_module)} error=#{inspect(e)}",
        :error
      )

      {:abort, e}
  end

  # Keys of the rows to copy: those the target lacks and, with `:diff_fields`,
  # those it has with other values
  defp missing_ids(source_repo, target_repo, schema_module, config) do
    case config do
      %{diff_fields: fields, id_field: id_fields} ->
        query = from(s in schema_module, select: map(s, ^fields))

        source_repo
        |> rows_only_in(target_repo, query)
        |> MapSet.new(fn row -> id_fields |> Enum.map(&row[&1]) |> List.to_tuple() end)

      %{id_field: id_field} ->
        rows_only_in(source_repo, target_repo, KeyQueries.keys(schema_module, id_field))
    end
  end

  defp rows_only_in(source_repo, target_repo, query) do
    [source, target] = Enum.map([source_repo, target_repo], &MapSet.new(&1.all(query)))

    MapSet.difference(source, target)
  end

  # Copy missing rows batch by batch. What Postgres rejects is skipped and we
  # continue with the remaining batches; a connection-level failure halts the table.
  defp copy_missing_batches(
         source_repo,
         target_repo,
         schema_module,
         missing_ids,
         batch_size,
         config
       ) do
    missing_ids
    |> MapSet.to_list()
    |> Stream.chunk_every(batch_size)
    |> Enum.reduce_while({:copied, 0, nil}, fn batch_ids, {:copied, total, first_error} ->
      case copy_batch(source_repo, target_repo, schema_module, batch_ids, config) do
        {:ok, count} -> {:cont, {:copied, total + count, first_error}}
        {:partial, count, reason} -> {:cont, {:copied, total + count, first_error || reason}}
        {:abort, reason} -> {:halt, {:abort, reason}}
      end
    end)
    |> case do
      {:abort, reason} -> {:abort, reason}
      {:copied, total, nil} -> {:ok, total}
      {:copied, total, reason} -> {:partial, total, reason}
    end
  end

  defp copy_batch(source_repo, target_repo, schema_module, batch_ids, config) do
    case sync_batch(source_repo, target_repo, schema_module, batch_ids, config) do
      {:ok, count} ->
        {:ok, count}

      {:error, %Postgrex.Error{postgres: %{code: code}}} when code in @row_faults ->
        copy_row_by_row(source_repo, target_repo, schema_module, batch_ids, config)

      {:error, %Postgrex.Error{postgres: %{}} = reason} ->
        log("skipping batch schema=#{inspect(schema_module)} reason=#{inspect(reason)}", :error)
        {:partial, 0, reason}

      {:error, reason} ->
        {:abort, reason}
    end
  end

  # A rejection that is not about the row itself (a full disk) ends the retry:
  # the rows after it would fail the same way
  defp copy_row_by_row(source_repo, target_repo, schema_module, batch_ids, config) do
    batch_ids
    |> Enum.reduce_while({0, []}, fn id, {copied, rejected} ->
      case sync_batch(source_repo, target_repo, schema_module, [id], config) do
        {:ok, count} ->
          {:cont, {copied + count, rejected}}

        {:error, %Postgrex.Error{postgres: %{code: code}} = reason} when code in @row_faults ->
          {:cont, {copied, [{id, reason} | rejected]}}

        {:error, %Postgrex.Error{postgres: %{}} = reason} ->
          {:halt, {copied, [{id, reason} | rejected]}}

        {:error, reason} ->
          {:halt, {:abort, reason}}
      end
    end)
    |> case do
      {:abort, reason} -> {:abort, reason}
      {copied, []} -> {:ok, copied}
      {copied, rejected} -> {:partial, copied, log_rejected(rejected, schema_module)}
    end
  end

  # One line per batch; returns the first error
  defp log_rejected(rejected, schema_module) do
    [{_id, first_error} | _] = rejected = Enum.reverse(rejected)
    ids = Enum.map(rejected, fn {id, _reason} -> id end)

    log(
      "skipping rows schema=#{inspect(schema_module)} count=#{length(ids)} ids=#{inspect(ids)} first_reason=#{inspect(first_error)}",
      :error
    )

    first_error
  end

  # Sync a batch of rows
  defp sync_batch(source_repo, target_repo, schema_module, batch_ids, config) do
    id_field = config.id_field

    rows =
      source_repo.all(KeyQueries.rows(schema_module, id_field, batch_ids))

    db_fields = schema_module.__schema__(:fields)

    entries =
      Enum.map(rows, fn row ->
        row
        |> Map.from_struct()
        |> Map.take(db_fields)
        |> maybe_add_timestamps(schema_module)
      end)

    insert_all_safe(target_repo, schema_module, entries, config)
  end

  # Safe wrapper for insert_all that handles conflicts
  defp insert_all_safe(_repo, _schema_module, entries, _config) when entries == [] do
    {:ok, 0}
  end

  defp insert_all_safe(repo, schema_module, entries, config) do
    opts = build_insert_opts(config)

    {count, _} = repo.insert_all(schema_module, entries, opts)

    {:ok, count}
  rescue
    e in Postgrex.Error ->
      {:error, e}

    e ->
      {:error, e}
  end

  defp build_insert_opts(config) do
    base_opts = [conflict_target: config.conflict_target]

    case config.on_conflict do
      :nothing ->
        Keyword.put(base_opts, :on_conflict, :nothing)

      :replace_all ->
        Keyword.put(base_opts, :on_conflict, :replace_all)

      {:update, fields} when is_list(fields) ->
        Keyword.put(base_opts, :on_conflict, {:replace, fields})

      %Ecto.Query{} = query ->
        Keyword.put(base_opts, :on_conflict, query)

      _ ->
        Keyword.put(base_opts, :on_conflict, :nothing)
    end
  end

  # Timestamps

  defp maybe_add_timestamps(attrs, schema_module) do
    now = Chat.TimeKeeper.now() |> DateTime.truncate(:second)

    attrs
    |> maybe_put_timestamp(:inserted_at, now, schema_module)
    |> maybe_put_timestamp(:updated_at, now, schema_module)
  end

  defp maybe_put_timestamp(attrs, field, value, schema_module) do
    if has_field?(schema_module, field) and is_nil(Map.get(attrs, field)) do
      Map.put(attrs, field, value)
    else
      attrs
    end
  end

  defp has_field?(schema_module, field) do
    field in schema_module.__schema__(:fields)
  end
end
