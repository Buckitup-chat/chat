defmodule Chat.TimeKeeper.NetworkTime do
  @moduledoc """
  Asks the network for the time while a device is online, for `Chat.TimeKeeper`.

  Two sources, each enough alone: NTP, and the latest block of the chain when
  `RPC_URL` is set. `TimeKeeper.network_time/2` decides what each is worth.

  Runs under `Chat.Recovery.Connectivity`, whatever recovery service is on: asks
  when the internet comes up, then every `refresh_every` ms (1 h), or every
  `retry_after` ms (1 min) while NTP does not answer. Not on a server, whose OS
  keeps the clock.
  """

  use GenServer

  use Toolbox.OriginLog

  alias Chat.Recovery.Config
  alias Chat.TimeKeeper
  alias Chat.TimeKeeper.RealTime
  alias Chat.TimeKeeper.Source
  alias RecoveryCore.Eth.Rpc

  @defaults [
    refresh_every: :timer.hours(1),
    retry_after: :timer.minutes(1),
    try_ntp: &Source.try_ntp/0,
    rpc_opts: []
  ]

  @doc "Network time as a service of the connectivity switch"
  def service, do: {:network_time, fn -> {__MODULE__, []} end, &RealTime.device_sets_clock?/0}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    opts = @defaults |> Keyword.merge(opts) |> Map.new()

    {:ok, opts |> Map.merge(%{sources: sources(opts), silent: []}), {:continue, :ask}}
  end

  @impl true
  def handle_continue(:ask, state), do: {:noreply, ask_sources(state)}

  @impl true
  def handle_info(:ask, state), do: {:noreply, ask_sources(state)}
  def handle_info(_message, state), do: {:noreply, state}

  defp sources(%{try_ntp: try_ntp, rpc_opts: rpc_opts}) do
    ntp = {:ntp, fn -> ntp_time(try_ntp) end}

    case Config.rpc_url() do
      nil -> [ntp]
      url -> [ntp, {:chain, fn -> Rpc.block_timestamp(url, "latest", rpc_opts) end}]
    end
  end

  # As at boot: a server older than this build has no time itself
  defp ntp_time(try_ntp) do
    case try_ntp.() do
      {:ok, unix} -> if unix >= RealTime.build_timestamp(), do: {:ok, unix}, else: :error
      :error -> :error
    end
  end

  # Each time is handed over at once: it ages while the next source is asked
  defp ask_sources(state) do
    state.sources
    |> Enum.reduce(state, fn {source, ask}, state ->
      case ask.() do
        {:ok, unix} ->
          TimeKeeper.network_time(source, unix)
          log_answering(state, source)

        _ ->
          log_silent(state, source)
      end
    end)
    |> tap(&schedule_next/1)
  end

  # Once when a source falls silent and once when it is back, not on every attempt
  defp log_silent(state, source) do
    if source in state.silent do
      state
    else
      [Atom.to_string(source), " gives no usable time"] |> log(:warning)
      %{state | silent: [source | state.silent]}
    end
  end

  defp log_answering(state, source) do
    if source in state.silent do
      [Atom.to_string(source), " gives the time again"] |> log(:info)
      %{state | silent: List.delete(state.silent, source)}
    else
      state
    end
  end

  defp schedule_next(state) do
    wait = if :ntp in state.silent, do: state.retry_after, else: state.refresh_every

    Process.send_after(self(), :ask, wait)
  end
end
