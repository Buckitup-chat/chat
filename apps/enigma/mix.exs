defmodule Enigma.MixProject do
  use Mix.Project

  def project do
    [
      app: :enigma,
      version: "0.1.0",
      elixir: "~> 1.14",
      start_permanent: Mix.env() == :prod,
      # One set of dependency versions with chat, which holds the lock
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      test_coverage: [summary: [threshold: 90]],
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto, :public_key]]

  defp deps, do: [{:keyx, "~> 0.4.1"}, {:jason, "~> 1.2", only: :test}]
end
