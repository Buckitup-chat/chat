defmodule RecoveryCore.MixProject do
  use Mix.Project

  def project do
    [
      app: :recovery_core,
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

  def application, do: [extra_applications: [:logger, :crypto]]

  defp deps do
    [
      {:enigma, path: "../enigma"},
      {:curvy, "~> 0.3.1"},
      {:jason, "~> 1.2"},
      {:req, "~> 0.5"},
      # Req.Test stubs
      {:plug, "~> 1.0", only: :test}
    ]
  end
end
