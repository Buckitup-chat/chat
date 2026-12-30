defmodule Chat.Pq.KeyWitnessBot.Card do
  @moduledoc """
  Keeps the `user_card` of `Chat.Pq.KeyWitnessBot` in Postgres: stores it at
  start and after the migrations have run (`{:store_migrated, _}`), whichever
  finds the table. A failed write is tried again every 5 s: without the card the
  owner cannot vouch for the bot.

  A direct write, not through `ShapeWriter` or ingest: it never triggers
  `OwnerBootstrap`, so the bot cannot become the device owner. The upsert keeps
  the newer `owner_timestamp`. From there Electric sync carries the card like
  any other.
  """

  use GenServer
  use Toolbox.OriginLog

  alias Chat.Data.Schemas.UserCard
  alias Chat.Data.User
  alias Chat.Pq.KeyWitnessBot
  alias Phoenix.PubSub

  @retry_after :timer.seconds(5)

  @doc "Stores the bot's card, unless the stored one has its name already"
  @spec store() :: :ok | {:error, String.t()}
  def store do
    name = KeyWitnessBot.name()

    # A new card on every start would be synced to every peer again
    case User.get_card(KeyWitnessBot.user_hash()) do
      %{name: ^name} -> :ok
      _ -> upsert(KeyWitnessBot.card())
    end
  rescue
    e -> {:error, inspect(e.__struct__)}
  catch
    :exit, reason -> {:error, inspect(reason)}
  end

  defp upsert(card) do
    {:ok, _} =
      %UserCard{} |> UserCard.create_changeset(Map.from_struct(card)) |> User.upsert_card()

    :ok
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    PubSub.subscribe(Chat.PubSub, "storage")
    retry_after = Keyword.get(opts, :retry_after, @retry_after)

    {:ok, %{retry_after: retry_after, retry: nil}, {:continue, :store}}
  end

  @impl true
  def handle_continue(:store, state), do: {:noreply, store_or_retry(state)}

  @impl true
  def handle_info(message, state) do
    case message do
      {:store_migrated, _unit} -> {:noreply, store_or_retry(state)}
      :retry -> {:noreply, store_or_retry(state)}
      _ -> {:noreply, state}
    end
  end

  defp store_or_retry(state) do
    if state.retry, do: Process.cancel_timer(state.retry)

    case store() do
      :ok ->
        %{state | retry: nil}

      {:error, reason} ->
        ["card is not stored: ", reason] |> log(:warning)
        %{state | retry: Process.send_after(self(), :retry, state.retry_after)}
    end
  end
end
