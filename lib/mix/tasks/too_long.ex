defmodule Mix.Tasks.TooLong do
  @shortdoc "Fails when a source file is over the line limit"
  @moduledoc """
  Enforces the 300-line file limit on `lib/` and `test/`, of chat and of `apps/*` (`*.ex`, `*.exs`, `*.heex`).

  Fails and names every file over the limit.

      mix too_long

  Options: `--limit` (default 300).
  """
  use Mix.Task

  @limit 300
  @sources [
    "{lib,test}/**/*.{ex,exs,heex}",
    "apps/*/{lib,test}/**/*.{ex,exs,heex}"
  ]

  @impl Mix.Task
  def run(args) do
    {opts, _} = OptionParser.parse!(args, strict: [limit: :integer])
    limit = opts |> Keyword.get(:limit, @limit)

    @sources
    |> Enum.flat_map(&Path.wildcard/1)
    |> Map.new(&{&1, line_count(&1)})
    |> check(limit)
    |> tap(&Enum.each(&1, fn result -> result |> format() |> Mix.shell().info() end))
    |> case do
      [] -> Mix.shell().info("No files over #{limit} lines")
      problems -> problems |> failure_message(limit) |> IO.iodata_to_binary() |> Mix.raise()
    end
  end

  @doc """
  Files over the limit, as `%{path, lines}` maps sorted by path.

  An empty list means the check passes.
  """
  def check(counts, limit) do
    for({file, lines} <- counts, lines > limit, do: %{path: file, lines: lines})
    |> Enum.sort_by(& &1.path)
  end

  defp format(%{path: file, lines: lines}), do: ["OVER  ", file, " ", to_string(lines), " lines"]

  defp failure_message(problems, limit) do
    limit = to_string(limit)

    [
      to_string(length(problems)),
      " file(s) over the ",
      limit,
      "-line limit. Split them to ",
      limit,
      " lines or less."
    ]
  end

  defp line_count(file), do: file |> File.read!() |> :binary.matches("\n") |> length()
end
