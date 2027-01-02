defmodule Chat.Storage.Pg.BatchSync.TableSyncRejectedRowsTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Chat.Storage.Pg.BatchSync.TableSync

  @moduletag :capture_log

  @config %{id_field: :id, conflict_target: [:id], on_conflict: :nothing}

  defmodule Row do
    use Ecto.Schema

    @primary_key {:id, :integer, autogenerate: false}
    schema "test_table" do
    end
  end

  # Answers the id diff with ids 1..4, and a batch query with the rows it asks for
  defmodule Source do
    def all(%Ecto.Query{wheres: [%{params: [{ids, _type}]}]}), do: Enum.map(ids, &%Row{id: &1})
    def all(_id_query), do: [1, 2, 3, 4]
  end

  # Fails an insert that holds a row of the process' `:faults`, `%{id => error}`
  defmodule Target do
    def all(_query), do: []

    def insert_all(_schema, entries, _opts) do
      send(self(), {:insert, Enum.map(entries, & &1.id)})
      faults = Process.get(:faults)

      case Enum.find(entries, &Map.has_key?(faults, &1.id)) do
        nil -> {length(entries), nil}
        %{id: id} -> raise faults[id]
      end
    end
  end

  test "a constraint error skips only the rejected rows and is logged once" do
    Process.put(:faults, %{2 => pg_error(:foreign_key_violation), 3 => pg_error(:check_violation)})

    log =
      capture_log(fn ->
        assert {:partial, 2, %Postgrex.Error{postgres: %{code: :foreign_key_violation}}} =
                 sync_rows()
      end)

    assert inserts() == [[1, 2, 3, 4], [1], [2], [3], [4]]
    # other async tests log here too
    assert [rejection] =
             log
             |> String.split("\n")
             |> Enum.filter(&(&1 =~ "first_reason=" and &1 =~ inspect(Row)))

    assert rejection =~ "ids=[2, 3]"
  end

  test "a full disk is not retried" do
    Process.put(:faults, %{2 => pg_error(:disk_full)})

    assert {:partial, 0, %Postgrex.Error{postgres: %{code: :disk_full}}} = sync_rows()
    assert inserts() == [[1, 2, 3, 4]]
  end

  test "a disk that fills up during the retry ends it" do
    Process.put(:faults, %{1 => pg_error(:unique_violation), 3 => pg_error(:disk_full)})

    assert {:partial, 1, %Postgrex.Error{postgres: %{code: :unique_violation}}} = sync_rows()
    assert inserts() == [[1, 2, 3, 4], [1], [2], [3]]
  end

  test "a lost connection during the retry aborts the table" do
    closed = %DBConnection.ConnectionError{message: "closed"}
    Process.put(:faults, %{1 => pg_error(:not_null_violation), 2 => closed})

    assert {:abort, ^closed} = sync_rows()
  end

  defp sync_rows, do: TableSync.sync_table(Source, Target, Row, 500, @config)

  defp pg_error(code), do: %Postgrex.Error{postgres: %{code: code, message: "rejected"}}

  defp inserts do
    receive do
      {:insert, ids} -> [ids | inserts()]
    after
      0 -> []
    end
  end
end
