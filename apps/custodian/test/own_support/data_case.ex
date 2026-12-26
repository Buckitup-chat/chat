defmodule Custodian.Test.DataCase do
  @moduledoc "A test with a host of its own (`Custodian.Test.TestHost`) and its database. Never async."

  use ExUnit.CaseTemplate

  alias Custodian.Test.Repo
  alias Custodian.Test.TestHost
  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      import Custodian.Test.TestHost
      import Ecto.Query

      alias Custodian.Test.Repo
    end
  end

  setup do
    :ok = Sandbox.checkout(Repo)
    Sandbox.mode(Repo, {:shared, self()})
    TestHost.start_host()
  end
end
