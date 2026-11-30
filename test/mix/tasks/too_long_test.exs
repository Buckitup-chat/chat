defmodule Mix.Tasks.TooLongTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Mix.Tasks.TooLong

  describe "check/2" do
    test "files under the limit pass" do
      assert [] = TooLong.check(%{"lib/a.ex" => 10, "lib/b.ex" => 300}, 300)
    end

    test "files over the limit fail, sorted by path" do
      counts = %{"lib/b.ex" => 400, "lib/a.ex" => 301, "lib/ok.ex" => 5}

      assert [%{path: "lib/a.ex", lines: 301}, %{path: "lib/b.ex", lines: 400}] =
               TooLong.check(counts, 300)
    end
  end

  describe "run/1" do
    @describetag :tmp_dir

    setup %{tmp_dir: dir} do
      cwd = File.cwd!()
      File.cd!(dir)
      on_exit(fn -> File.cd!(cwd) end)
      File.mkdir_p!("lib")
      :ok
    end

    test "passes when nothing is over the limit" do
      write_lines("lib/a.ex", 3)

      assert capture_io(fn -> TooLong.run(["--limit", "5"]) end) =~ "No files over 5 lines"
    end

    test "fails and names a file over the limit" do
      write_lines("lib/a.ex", 6)

      output =
        capture_io(fn ->
          assert_raise Mix.Error, ~r/1 file\(s\) over the 5-line limit/, fn ->
            TooLong.run(["--limit", "5"])
          end
        end)

      assert output =~ "OVER  lib/a.ex 6 lines"
    end
  end

  defp write_lines(file, n), do: File.write!(file, String.duplicate("x\n", n))
end
