defmodule Chat.Recovery.Notifications.Delivery.Sender do
  @moduledoc """
  One sender process per channel: every `tick_every` ms (5 s) it runs
  `Chat.Recovery.Notifications.Delivery.pass/2`.

  A process of its own for each, so a slow webhook does not hold up Telegram.
  A failed pass (the database down or starting) is logged; the next tries again.

  Runs under `Chat.Recovery.Connectivity` while `NOTIFICATIONS_ENABLED`: from
  boot on a server, while there is internet on a device.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Config
  alias Chat.Recovery.Notifications.Channel
  alias Chat.Recovery.Notifications.Delivery
  alias Chat.TimeKeeper

  @defaults [tick_every: :timer.seconds(5)]

  @doc "The senders as services of the connectivity switch, one per channel"
  def services, do: Channel.all() |> Enum.map(&service/1)

  defp service(channel) do
    child_spec = fn -> {__MODULE__, channel: channel} end
    enabled? = fn -> Config.enabled?(:notifications) end

    {name(channel), child_spec, enabled?}
  end

  @doc "Starts the sender of `opts[:channel]`"
  def start_link(opts) do
    channel = Keyword.fetch!(opts, :channel)

    GenServer.start_link(__MODULE__, opts, name: name(channel))
  end

  # Server callbacks

  @impl true
  def init(opts) do
    state = @defaults |> Keyword.merge(opts) |> Map.new()
    schedule_tick(state)

    {:ok, state}
  end

  @impl true
  def handle_info(:tick, state) do
    deliver_due(state.channel)
    schedule_tick(state)

    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp deliver_due(channel) do
    Delivery.pass(channel, TimeKeeper.now_unix())
  rescue
    e -> ["pass failed: ", Exception.message(e)] |> log(:warning)
  catch
    :exit, reason -> ["pass failed: ", inspect(reason)] |> log(:warning)
  end

  defp schedule_tick(state), do: Process.send_after(self(), :tick, state.tick_every)

  # `…Telegram.Sender`, `…Webhook.Sender`
  defp name(channel), do: Module.concat(channel, Sender)
end
