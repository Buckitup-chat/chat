defmodule Chat.TimeKeeper.Source do
  @moduledoc false

  @ntp_timeout 3_000
  @ntp_servers ["pool.ntp.org", "time.google.com", "time.cloudflare.com"]
  @ntp_port 123
  @ntp_epoch_offset 2_208_988_800

  @doc "Try to get time from NTP servers. Returns `{:ok, unix}` or `:error`."
  def try_ntp(timeout \\ @ntp_timeout) do
    Enum.find_value(@ntp_servers, :error, fn server ->
      case ntp_query(server, timeout) do
        {:ok, unix} -> {:ok, unix}
        :error -> nil
      end
    end)
  end

  @doc "Read persisted unix timestamp from file; `nil` when it holds no time."
  def read_persisted_time(path) do
    with {:ok, content} <- File.read(path),
         {unix, _} <- content |> String.trim() |> Integer.parse(),
         {:ok, time} <- DateTime.from_unix(unix) do
      time
    else
      _ -> nil
    end
  end

  def persist_path do
    Application.get_env(:chat, :timekeeper_path, "priv/timekeeper_time")
  end

  # --- NTP ---

  defp ntp_query(server, timeout) do
    with {:ok, addr} <- resolve_host(server, timeout),
         {:ok, socket} <- :gen_udp.open(0, [:binary, active: false]) do
      exchange(socket, addr, timeout)
    else
      _ -> :error
    end
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  # Connected, the socket takes packets from the asked server only, and the
  # random timestamp ties the reply to this request: the first packet is taken.
  # Closed whatever comes: the asking process lives on (`NetworkTime`)
  defp exchange(socket, addr, timeout) do
    transmit_timestamp = :crypto.strong_rand_bytes(8)

    with :ok <- :gen_udp.connect(socket, addr, @ntp_port),
         :ok <- :gen_udp.send(socket, ntp_request_packet(transmit_timestamp)),
         {:ok, {_, _, response}} <- :gen_udp.recv(socket, 0, timeout) do
      parse_ntp_response(response, transmit_timestamp)
    else
      _ -> :error
    end
  after
    :gen_udp.close(socket)
  end

  defp resolve_host(server, timeout) do
    case :inet.getaddr(~c"#{server}", :inet, timeout) do
      {:ok, addr} -> {:ok, addr}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  # Leap indicator 0, version 3, mode 3 (client)
  defp ntp_request_packet(transmit_timestamp) do
    <<0x1B, 0::size(39 * 8), transmit_timestamp::binary-size(8)>>
  end

  # Mode 4 is a server's reply, which returns the request's timestamp as the
  # originate one. Leap indicator 3 and stratum 0 are of a server that has no
  # time itself
  defp parse_ntp_response(response, transmit_timestamp) do
    case response do
      <<leap::2, _version::3, 4::3, stratum, _::binary-size(22),
        ^transmit_timestamp::binary-size(8), _receive_timestamp::64, seconds::32, _fraction::32,
        _::binary>>
      when leap != 3 and stratum != 0 and seconds > @ntp_epoch_offset ->
        {:ok, seconds - @ntp_epoch_offset}

      _ ->
        :error
    end
  end
end
