defmodule Chat.Firmware.Disk do
  @moduledoc "Free space of the filesystem holding a path, via `df`."

  @spec available(Path.t()) :: {:ok, non_neg_integer()} | {:error, :df_failed}
  def available(path) do
    case System.cmd("df", ["-B1", "--output=avail", path], stderr_to_stdout: true) do
      {output, 0} ->
        output
        |> String.split("\n", trim: true)
        |> List.last()
        |> String.trim()
        |> parse_bytes()

      _ ->
        {:error, :df_failed}
    end
  end

  defp parse_bytes(text) do
    case Integer.parse(text) do
      {bytes, _} -> {:ok, bytes}
      :error -> {:error, :df_failed}
    end
  end
end
