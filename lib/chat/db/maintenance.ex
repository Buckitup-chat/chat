defmodule Chat.Db.Maintenance do
  @moduledoc "DB size and operation mode functions"

  @free_space_buffer_100mb 100 * 1024 * 1024

  def path_writable_size(path) do
    path_free_space(path) - @free_space_buffer_100mb
  end

  def path_free_space(path) do
    case path_available(path) do
      {:ok, bytes} -> bytes
      {:error, _} -> 0
    end
  end

  @doc "Bytes available on the filesystem holding `path` (POSIX `df`, works with BusyBox)."
  @spec path_available(Path.t()) :: {:ok, non_neg_integer()} | {:error, :df_failed}
  def path_available(path) do
    with {output, 0} <- System.cmd("df", ["-Pk", "--", path], stderr_to_stdout: true),
         {:ok, kbytes} <- parse_available_kbytes(output) do
      {:ok, kbytes * 1024}
    else
      _ -> {:error, :df_failed}
    end
  rescue
    ErlangError -> {:error, :df_failed}
  end

  defp parse_available_kbytes(df_output) do
    df_output
    |> String.split("\n", trim: true)
    |> List.last("")
    |> String.split(" ", trim: true)
    |> case do
      [_device, _total, _used, available | _] -> Integer.parse(available)
      _ -> :error
    end
    |> case do
      {kbytes, ""} -> {:ok, kbytes}
      _ -> :error
    end
  end

  def path_to_device(path) do
    with true <- File.exists?(path),
         {data, 0} <- System.cmd("df", ["-P", path]),
         [_header, row] <- String.split(data, "\n", trim: true),
         [full_device | _] <- String.split(row, " ", trim: true) do
      full_device
    else
      _ -> nil
    end
  end

  def device_to_path(device) do
    with {data, 0} <- System.cmd("df", ["-P"]),
         [_header | rows] <- String.split(data, "\n", trim: true),
         row <- Enum.find(rows, &String.starts_with?(&1, device)),
         false <- is_nil(row),
         [_, _, _, _, _, path] <- String.split(row, " ", trim: true) do
      path
    else
      _ -> nil
    end
  end

  def db_size(db) do
    db
    |> CubDB.current_db_file()
    |> File.stat!()
    |> Map.get(:size)
  end

  def db_free_space(db) do
    db
    |> CubDB.data_dir()
    |> path_free_space()
  end
end
