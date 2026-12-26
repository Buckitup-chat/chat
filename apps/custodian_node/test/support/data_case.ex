defmodule CustodianNode.Test.DataCase do
  @moduledoc "A test with the node's repo, shared with every process. Never async."

  use ExUnit.CaseTemplate

  alias CustodianNode.Repo
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.checkout(Repo)
    Sandbox.mode(Repo, {:shared, self()})
  end
end
