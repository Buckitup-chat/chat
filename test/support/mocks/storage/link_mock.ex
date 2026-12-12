defmodule ChatSupport.Mocks.Storage.LinkMock do
  @moduledoc """
  Stand-in for `Chat.Storage.Link` in `LinkRunner` / `PlanRunner` tests.

  `bootstrap/1` reports `{:bootstrap_started, pid}` to `:test` and blocks until
  that pid gets `:release`; with `to: :crash` it raises instead. `stop/1`
  reports `{:link_stopped, id}`.
  """

  defstruct [:from, :to, :test]

  def id(%__MODULE__{from: from, to: to}), do: {from, to}

  def bootstrap(%__MODULE__{to: :crash}), do: raise("cub of a pulled drive went away")

  def bootstrap(%__MODULE__{test: test}) do
    send(test, {:bootstrap_started, self()})

    receive do
      :release -> :ok
    end
  end

  def replicate(%__MODULE__{}), do: :ok
  def lag(%__MODULE__{}), do: {:ok, 0}
  def await(_links, :chunks, _opts), do: :ok

  def stop(%__MODULE__{test: test} = link) do
    send(test, {:link_stopped, id(link)})
    :ok
  end
end

defmodule ChatSupport.Mocks.Storage.LinksMock do
  @moduledoc "No-op `Chat.Storage.Links` for runs with `LinkMock` links."
  def put_status(_link, _status), do: :ok
  def put_lag(_link, _bytes), do: :ok
end
