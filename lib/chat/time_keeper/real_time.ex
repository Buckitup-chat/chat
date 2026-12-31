defmodule Chat.TimeKeeper.RealTime do
  @moduledoc """
  The time `Chat.TimeKeeper` can trust, and how far past it a client may push.

  Where the OS keeps the clock (no `:set_time`: a server), real time is the OS
  clock. A device sets its own clock, so it knows real time only once a network
  source answered and `put/1` recorded it. NTP at boot does so today; a source
  asked later reports here too.
  """

  @key {__MODULE__, :offset}

  # Lets a client correct a drifting device clock, and stays well inside the
  # 300 s request window of the recovery node.
  @client_lead 60

  @doc "Records the time a network source answered. It keeps running from here."
  def put(unix) when is_integer(unix) do
    :persistent_term.put(@key, unix - System.monotonic_time(:second))
  end

  @doc "Real time in unix seconds, `nil` while unknown"
  def unix do
    if device_sets_clock?(), do: network_time(), else: System.os_time(:second)
  end

  @doc """
  Whether a client's time may move the clock. The limit counts from real time,
  not from the current clock, so repeated pushes don't add up.
  """
  def allows?(client_unix) do
    case unix() do
      nil -> true
      real_unix -> client_unix <= real_unix + @client_lead
    end
  end

  defp network_time do
    case :persistent_term.get(@key, nil) do
      nil -> nil
      offset -> System.monotonic_time(:second) + offset
    end
  end

  defp device_sets_clock?, do: Application.get_env(:chat, :set_time, false)
end
