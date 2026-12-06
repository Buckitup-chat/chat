defmodule Chat.Db.MaintenanceDfTest do
  use ExUnit.Case, async: true

  alias Chat.Db.Maintenance

  @moduletag :tmp_dir

  test "available space of an existing dir", %{tmp_dir: dir} do
    assert {:ok, bytes} = Maintenance.path_available(dir)
    assert bytes > 0
    # two df calls on a disk shared with async tests: free space drifts between them
    assert_in_delta Maintenance.path_free_space(dir), bytes, 100 * 1024 * 1024
  end

  test "missing path fails" do
    assert {:error, :df_failed} = Maintenance.path_available("/no/such/path")
    assert 0 == Maintenance.path_free_space("/no/such/path")
  end

  test "path looking like an option is not taken as one" do
    assert {:error, :df_failed} = Maintenance.path_available("--version")
  end
end
