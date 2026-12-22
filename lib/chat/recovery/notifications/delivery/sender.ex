defmodule Chat.Recovery.Notifications.Delivery.Sender do
  @moduledoc """
  One process per channel, so a slow webhook does not hold up Telegram: every
  `tick_every` ms (5 s) it runs `Chat.Recovery.Notifications.Delivery.pass/2`.
  A failed pass (the database down or starting) is logged; the next tries again.

  Runs under `Chat.Recovery.Connectivity` while `NOTIFICATIONS_ENABLED`: from
  boot on a server, while there is internet on a device.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Config
  alias Chat.Recovery.Notifications.Channel
  alias Chat.Recovery.Notifications.Delivery
  alias Chat.Recovery.Notifications.Telegram
  alias Chat.Recovery.Notifications.Webhook
  alias Chat.TimeKeeper

  @defaults [tick_every: :timer.seconds(5)]
  @names %{Telegram => __MODULE__.Telegram, Webhook => __MODULE__.Webhook}

  @doc "The senders as services of the connectivity switch, one per channel"
  def services do
    for channel <- Channel.all() do
      {name(channel), fn -> {__MODULE__, channel: channel} end,
       fn -> Config.enabled?(:notifications) end}
    end
  end

  def child_spec(opts),
    do: %{
      id: opts |> Keyword.fetch!(:channel) |> name(),
      start: {__MODULE__, :start_link, [opts]}
    }

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: opts |> Keyword.fetch!(:channel) |> name())

  defp name(channel), do: Map.fetch!(@names, channel)

  @impl true
  def init(opts) do
    state = @defaults |> Keyword.merge(opts) |> Map.new()
    schedule(state.tick_every)

    {:ok, state}
  end

  @impl true
  def handle_info(message, state) do
    case message do
      :tick ->
        pass(state.channel)
        schedule(state.tick_every)

      _ ->
        :ok
    end

    {:noreply, state}
  end

  defp schedule(tick_every), do: Process.send_after(self(), :tick, tick_every)

  defp pass(channel) do
    Delivery.pass(channel, TimeKeeper.now_unix())
  rescue
    e -> ["pass failed: ", Exception.message(e)] |> log(:warning)
  catch
    :exit, reason -> ["pass failed: ", inspect(reason)] |> log(:warning)
  end
end
