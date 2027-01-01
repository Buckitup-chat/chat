defmodule Chat.TimeKeeper.RealTime do
  @moduledoc """
  The time `Chat.TimeKeeper` can trust, and how far past it a client may push.

  Where the OS keeps the clock (no `:set_time`: a server), real time is the OS
  clock. A device sets its own clock, so it knows real time only once a network
  source it trusts answered and `put/1` recorded it: NTP, at boot or later while
  there is internet (`Chat.TimeKeeper.NetworkTime`).
  """

  @key {__MODULE__, :offset}

  # Lets a client correct a drifting device clock, and stays well inside the
  # 300 s request window of the recovery node.
  @client_lead 60

  @build_timestamp System.os_time(:second)

  # Ten years, more than a firmware stays in use
  @unverified_lead 3_653 * 24 * 60 * 60

  # How far one block may move the clock: a device can lie unused for months, and
  # a wrong block would move the clock for good
  @block_lead 366 * 24 * 60 * 60

  @doc "When this firmware was built, in unix seconds: real time can't be before it"
  def build_timestamp, do: @build_timestamp

  @doc """
  The latest time taken from a source that is not trusted, a client or the time
  file, while real time is unknown
  """
  def unverified_limit, do: @build_timestamp + @unverified_lead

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
  not from the current clock, so repeated pushes don't add up. While real time is
  unknown it is `unverified_limit/0`: a wild time would break the clock.
  """
  def allows?(client_unix) do
    case unix() do
      nil -> client_unix <= unverified_limit()
      real_unix -> client_unix <= real_unix + @client_lead
    end
  end

  @doc """
  Whether a block's time may move a clock that shows `current_unix`: held to the
  limits of a client, and to a year ahead
  """
  def plausible_block?(block_unix, current_unix),
    do: allows?(block_unix) and block_unix <= current_unix + @block_lead

  @doc "Whether this is a device, which sets its clock itself"
  def device_sets_clock?, do: Application.get_env(:chat, :set_time, false)

  defp network_time do
    case :persistent_term.get(@key, nil) do
      nil -> nil
      offset -> System.monotonic_time(:second) + offset
    end
  end
end
