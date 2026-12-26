defmodule Custodian.MixProject do
  use Mix.Project

  def project do
    [
      app: :custodian,
      version: "0.1.0",
      elixir: "~> 1.14",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      # One set of dependency versions with chat, which holds the lock
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      test_coverage: [
        summary: [threshold: 90],
        ignore_modules: [~r/^Custodian\.Test\./]
      ],
      deps: deps()
    ]
  end

  # No `mod:`: the host starts the node, see `Custodian.Host`
  def application, do: [extra_applications: [:logger, :crypto, :public_key]]

  # Chat compiles `test/support` into its own tests too
  defp elixirc_paths(:test), do: ["lib", "test/support", "test/own_support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:enigma, path: "../enigma"},
      {:recovery_core, path: "../recovery_core"},
      {:curvy, "~> 0.3.1"},
      {:ecto, "~> 3.7"},
      {:ecto_sql, "~> 3.7"},
      {:electric_cubdb, "~> 2.0"},
      {:plug_cowboy, "~> 2.5"},
      {:req, "~> 0.5"},
      {:toolbox, github: "Buckitup-chat/toolbox"},
      {:jason, "~> 1.2"},
      {:plug, "~> 1.0"},
      {:postgrex, "~> 0.16", only: :test}
    ]
  end
end
