defmodule Custodian.Host do
  @moduledoc """
  What the application that runs the node gives it. The node is a library: it
  knows its host only through these options, put once at boot with `setup/1`,
  before anything asks the node.

  Not in the application environment: that of a host which is itself a
  dependency (chat in a device's firmware) is not read.

  Required:
  - `repo:` a function that returns the Ecto repo with the node's tables;
  - `key_store:` a `Custodian.KeyStore`;
  - `deployment:` a function that returns the `t:deployment/0` the node serves,
    or `nil` when this host may not run a node;
  - `owner:` a function that returns the `t:owner/0` of the host, or `nil` when
    it has none. Without a `sign_pkey` the owner's key must come with the
    endorsement, see `Custodian.Owner`.

  Optional:
  - `now:` the time in unix seconds, for hosts whose system clock may be off;
  - `online?:` whether the host has internet; `true` by default;
  - `on_endorsed:` called after a new endorsement is stored;
  - `subscribe_migrations:` called in the node's process when it starts, to have
    `{:store_migrated, term}` sent to it once the migrations of its store ran.
    Without it the node asks its store again until they have.
  """

  @type deployment :: %{
          required(:chain_id) => pos_integer(),
          required(:rpc_url) => String.t(),
          required(:contract) => String.t(),
          # `Req` options of the chain reads
          optional(:rpc_opts) => keyword()
        }

  @type owner :: %{required(:user_hash) => String.t(), optional(:sign_pkey) => binary()}

  @required [:repo, :key_store, :deployment, :owner]

  @doc "Puts the host's options, see the moduledoc. Raises on a missing or an unknown one."
  @spec setup(keyword()) :: :ok
  def setup(opts) do
    opts = Keyword.validate!(opts, @required ++ defaults())

    case @required -- Keyword.keys(opts) do
      [] -> :persistent_term.put(__MODULE__, Map.new(opts))
      missing -> raise ArgumentError, "the custodian node's host must give #{inspect(missing)}"
    end
  end

  defp defaults do
    [
      now: fn -> System.os_time(:second) end,
      online?: fn -> true end,
      on_endorsed: fn -> :ok end,
      subscribe_migrations: nil
    ]
  end

  @spec repo() :: module()
  def repo, do: get(:repo).()

  @spec key_store() :: module()
  def key_store, do: get(:key_store)

  @spec deployment() :: deployment() | nil
  def deployment, do: get(:deployment).()

  @spec owner() :: owner() | nil
  def owner, do: get(:owner).()

  @doc "The host's time, in unix seconds"
  @spec now_unix() :: integer()
  def now_unix, do: get(:now).()

  @doc "The host's time"
  @spec now() :: DateTime.t()
  def now, do: now_unix() |> DateTime.from_unix!()

  @spec online?() :: boolean()
  def online?, do: get(:online?).()

  @spec endorsed() :: term()
  def endorsed, do: get(:on_endorsed).()

  @doc "Whether the host will tell the calling process that the migrations ran"
  @spec subscribe_migrations() :: boolean()
  def subscribe_migrations do
    if subscribe = get(:subscribe_migrations) do
      subscribe.()
      true
    else
      false
    end
  end

  defp get(key), do: __MODULE__ |> :persistent_term.get() |> Map.fetch!(key)
end
