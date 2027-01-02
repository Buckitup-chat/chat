defmodule Chat.Storage.Pg.BatchSync.TableSyncRetryTest do
  use ExUnit.Case, async: true

  alias Chat.Storage.Pg.BatchSync.TableSync

  @moduletag :capture_log

  @config %{id_field: :id, conflict_target: [:id], on_conflict: :nothing}
  @closed %DBConnection.ConnectionError{message: "connection not available"}

  defmodule Row do
    use Ecto.Schema

    @primary_key {:id, :integer, autogenerate: false}
    schema "test_table" do
    end
  end

  # Raises the errors queued for a call, one per call; `nil` lets it pass
  defmodule Faults do
    def queue(call, errors), do: Process.put(call, errors)

    def pass(call) do
      send(self(), call)

      case Process.get(call, []) do
        [] -> :ok
        [error | rest] -> Process.put(call, rest) |> then(fn _ -> error && raise(error) end)
      end
    end
  end

  defmodule Source do
    def all(%Ecto.Query{wheres: [%{params: [{ids, _type}]}]}) do
      Faults.pass(:read_rows)
      Enum.map(ids, &%Row{id: &1})
    end

    def all(_id_query) do
      Faults.pass(:read_ids)
      ids = Process.get(:ids, [1, 2, 3, 4])
      Process.put(:ids, Process.get(:later_ids, ids))
      ids
    end
  end

  # Keeps what was inserted, so that a second diff sees it
  defmodule Target do
    def all(_query), do: Process.get(:stored, [])

    def insert_all(_schema, entries, _opts) do
      Faults.pass(:insert)
      Process.put(:stored, all(nil) ++ Enum.map(entries, & &1.id))
      {length(entries), nil}
    end
  end

  for call <- [:read_ids, :read_rows, :insert] do
    test "a timeout in #{call} is tried again" do
      Faults.queue(unquote(call), [pg_error(:query_canceled)])

      assert {:ok, 4} = sync_rows()
      assert [1, 2, 3, 4] == stored()
    end

    test "a timeout in #{call} that stays aborts after 3 attempts" do
      Faults.queue(unquote(call), List.duplicate(pg_error(:query_canceled), 5))

      assert {:abort, %Postgrex.Error{postgres: %{code: :query_canceled}}} = sync_rows()
      assert 3 == calls(unquote(call))
    end
  end

  test "a connection the pool could not give is asked for again" do
    Faults.queue(:insert, [@closed])

    assert {:ok, 4} = sync_rows()
  end

  test "the rows of every attempt are counted, and copied once" do
    Faults.queue(:read_rows, [nil, pg_error(:deadlock_detected)])

    assert {:ok, 4} = sync_rows(2)
    assert [1, 2, 3, 4] == stored()
    assert 2 == calls(:insert)
  end

  # Else nobody would be told of the vouches the first attempt copied
  test "the rows of an earlier attempt count when the last one copies none" do
    Faults.queue(:read_rows, [nil, pg_error(:query_canceled)])
    Process.put(:later_ids, [1, 2])

    assert {:ok, 2} = sync_rows(2)
  end

  test "a timeout while a rejected batch goes row by row is tried again" do
    rejected = pg_error(:unique_violation)
    Faults.queue(:insert, [rejected, nil, pg_error(:query_canceled)])

    assert {:ok, 4} = sync_rows()
    assert [1, 2, 3, 4] == stored()
  end

  for code <- [:unique_violation, :disk_full, :data_corrupted] do
    test "#{code} is not transient" do
      Faults.queue(:insert, List.duplicate(pg_error(unquote(code)), 5))

      assert {:partial, 0, %Postgrex.Error{postgres: %{code: unquote(code)}}} = sync_rows()
      assert 1 == calls(:read_ids)
    end
  end

  defp sync_rows(batch_size \\ 500),
    do: TableSync.sync_table(Source, Target, Row, batch_size, @config)

  defp pg_error(code), do: %Postgrex.Error{postgres: %{code: code, message: "failed"}}

  defp stored, do: Enum.sort(Process.get(:stored))

  defp calls(call) do
    receive do
      ^call -> 1 + calls(call)
    after
      0 -> 0
    end
  end
end
