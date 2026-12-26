defmodule CustodianNode.MixProject do
  use Mix.Project

  def project do
    [
      app: :custodian_node,
      version: "0.1.0",
      elixir: "~> 1.14",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      # One set of dependency versions with chat, which holds the lock
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      test_coverage: [
        summary: [threshold: 90],
        ignore_modules: [~r/^Custodian\.Test\./, ~r/^CustodianNode\.Test\./]
      ],
      releases: [
        custodian_node: [version: build_version(), include_executables_for: [:unix]]
      ],
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger]] ++ callback(Mix.env())

  # The tests start the node's tree themselves, with a config of their own
  defp callback(:test), do: []
  defp callback(_), do: [mod: {CustodianNode.Application, []}]

  defp elixirc_paths(:test),
    do: ["lib", "test/support", Path.expand("../custodian/test/support", __DIR__)]

  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:custodian, path: "../custodian"},
      {:ecto_sql, "~> 3.7"},
      {:postgrex, "~> 0.16"},
      {:toolbox, github: "Buckitup-chat/toolbox"},
      # For the shared fixtures of `custodian`
      {:enigma, path: "../enigma"},
      {:recovery_core, path: "../recovery_core"},
      {:curvy, "~> 0.3.1"},
      {:jason, "~> 1.2"},
      {:plug, "~> 1.0"},
      {:req, "~> 0.5"}
    ]
  end

  defp build_version do
    case System.cmd("git", ~w|log -1 --date=format:%Y-%m-%d --format=%cd_%h|) do
      {version, 0} -> String.trim(version)
      _ -> "unknown"
    end
  end
end
