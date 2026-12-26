defmodule Chat.Pq.KeyWitnessBot.Card do
  @moduledoc """
  Keeps the `user_card` of `Chat.Pq.KeyWitnessBot` in Postgres: stores it at
  start and after the migrations have run (`{:store_migrated, _}`), whichever
  finds the table.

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

  @doc "Stores the bot's card, unless the stored one has its name already"
  @spec store() :: :ok
  def store do
    name = KeyWitnessBot.name()

    # A new card on every start would be synced to every peer again
    case User.get_card(KeyWitnessBot.user_hash()) do
      %{name: ^name} -> :ok
      _ -> upsert(KeyWitnessBot.card())
    end
  end

  defp upsert(card) do
    {:ok, _} =
      %UserCard{} |> UserCard.create_changeset(Map.from_struct(card)) |> User.upsert_card()

    :ok
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    PubSub.subscribe(Chat.PubSub, "storage")

    {:ok, nil, {:continue, :store}}
  end

  @impl true
  def handle_continue(:store, state) do
    try_store()

    {:noreply, state}
  end

  @impl true
  def handle_info(message, state) do
    with {:store_migrated, _unit} <- message, do: try_store()

    {:noreply, state}
  end

  # Before the migrations there is no repo or no table: the message after them comes
  defp try_store do
    store()
  rescue
    e -> ["card is not stored: ", inspect(e.__struct__)] |> log(:warning)
  catch
    :exit, reason -> ["card is not stored: ", inspect(reason)] |> log(:warning)
  end
end
