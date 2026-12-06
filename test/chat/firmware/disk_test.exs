defmodule Chat.Firmware.DiskTest do
  use ExUnit.Case, async: true

  alias Chat.Firmware.Disk

  @moduletag :tmp_dir

  test "available space of an existing dir", %{tmp_dir: dir} do
    assert {:ok, bytes} = Disk.available(dir)
    assert bytes > 0
  end

  test "missing path fails" do
    assert {:error, :df_failed} = Disk.available("/no/such/path")
  end
end
