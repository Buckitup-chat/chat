defmodule Chat.Test.RecoveryReadApiFixtures do
  @moduledoc """
  A made-up chain and what the TypeScript read API answers about it.

  `test/fixtures/recovery/read_api.json` was recorded from a build of
  `backitup-recovery-backend@9ba2ab0` on MongoDB 7, with a stub in place of the
  chain's RPC: `logs` is what the stub gave its indexer, `responses` what its
  read API answered (without MongoDB's `_id`, `__v`, `createdAt`, `updatedAt`),
  `get_share` the stub's answers to `getShare`. The round states and access
  checks, which it reads live, are the stub's own rendering of the contract.
  """

  alias Chat.Recovery.Config
  alias Chat.Recovery.Indexer.Reader
  alias Chat.Repo
  alias Chat.Test.RecoveryChain

  @fixture "test/fixtures/recovery/read_api.json"
           |> File.read!()
           |> Jason.decode!()

  @external_resource "test/fixtures/recovery/read_api.json"

  def recorded, do: @fixture

  @doc "Recorded responses whose path matches"
  def responses(path), do: Enum.filter(@fixture["responses"], &(&1["path"] =~ path))

  def deployment, do: RecoveryChain.deployment(@fixture["start_block"])

  @doc "Indexes the recorded chain, or `logs`, into the test database"
  def index_chain(logs \\ @fixture["logs"], deployment \\ deployment()) do
    RecoveryChain.stub(@fixture["head_block"], logs)

    {:ok, :caught_up} =
      Reader.pass(
        Repo,
        %{
          deployment: deployment,
          rpc_url: "http://rpc.test",
          rpc_opts: RecoveryChain.rpc_opts(),
          reorg_depth: 0
        },
        false
      )

    :ok
  end

  @doc "Configures the recovery services for the chain until the test exits"
  def configure_chain(changes \\ %{}) do
    config = :persistent_term.get(Config)
    ExUnit.Callbacks.on_exit(fn -> :persistent_term.put(Config, config) end)

    config
    |> Map.merge(deployment())
    |> Map.put(:rpc_url, "http://127.0.0.1:1")
    |> Map.merge(changes)
    |> then(&:persistent_term.put(Config, &1))
  end
end
