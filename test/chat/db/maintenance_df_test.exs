defmodule Chat.Db.MaintenanceDfTest do
  use ExUnit.Case, async: true

  alias Chat.Db.Maintenance

  @moduletag :tmp_dir

  test "available space of an existing dir", %{tmp_dir: dir} do
    assert {:ok, bytes} = Maintenance.path_available(dir)
    assert bytes > 0
    assert Maintenance.path_free_space(dir) == bytes
  end

  test "missing path fails" do
    assert {:error, :df_failed} = Maintenance.path_available("/no/such/path")
    assert 0 == Maintenance.path_free_space("/no/such/path")
  end

  test "path looking like an option is not taken as one" do
    assert {:error, :df_failed} = Maintenance.path_available("--version")
  end
end
