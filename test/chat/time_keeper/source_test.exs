defmodule Chat.TimeKeeper.SourceTest do
  use ExUnit.Case, async: true

  import Support.Rewire

  alias Chat.TimeKeeper.Source

  @ntp_epoch_offset 2_208_988_800
  @unix 1_800_000_000

  # Leap indicator 0, version 4, mode 4 (server), stratum 2
  @synchronised_server <<0::2, 4::3, 4::3, 2>>

  defmodule InetOk do
    def getaddr(_host, _family, _timeout), do: {:ok, {127, 0, 0, 1}}
  end

  defmodule InetError do
    def getaddr(_host, _family, _timeout), do: {:error, :nxdomain}
  end

  defmodule InetRaise do
    def getaddr(_host, _family, _timeout), do: raise(ArgumentError, "bad host")
  end

  defmodule InetOnlyCloudflare do
    def getaddr(~c"time.cloudflare.com", _family, _timeout), do: {:ok, {127, 0, 0, 1}}
    def getaddr(_host, _family, _timeout), do: {:error, :nxdomain}
  end

  defmodule UdpReply do
    def open(_port, _opts), do: {:ok, :socket}

    def connect(:socket, addr, port) do
      Kernel.send(self(), {:connected, addr, port})
      :ok
    end

    def send(:socket, <<0x1B, _::binary-size(39), transmit_timestamp::binary-size(8)>>) do
      Kernel.send(self(), {:asked_with, transmit_timestamp})
      Process.put(:transmit_timestamp, transmit_timestamp)
      :ok
    end

    def recv(:socket, 0, _timeout) do
      reply = Process.get(:ntp_reply).(Process.get(:transmit_timestamp))
      {:ok, {{127, 0, 0, 1}, 123, reply}}
    end

    def close(:socket), do: Kernel.send(self(), :socket_closed)
  end

  defmodule UdpSendError do
    def open(_port, _opts), do: {:ok, :socket}
    def connect(_socket, _addr, _port), do: :ok
    def send(_socket, _packet), do: {:error, :enetunreach}
    def recv(_socket, _length, _timeout), do: {:error, :timeout}
    def close(_socket), do: Kernel.send(self(), :socket_closed)
  end

  defmodule UdpTimeout do
    def open(_port, _opts), do: {:ok, :socket}
    def connect(_socket, _addr, _port), do: :ok
    def send(_socket, _packet), do: :ok
    def recv(_socket, _length, _timeout), do: {:error, :timeout}
    def close(_socket), do: Kernel.send(self(), :socket_closed)
  end

  defmodule UdpExit do
    def open(_port, _opts), do: exit(:port_closed)
    def connect(_socket, _addr, _port), do: :ok
    def send(_socket, _packet), do: :ok
    def recv(_socket, _length, _timeout), do: {:error, :closed}
    def close(_socket), do: :ok
  end

  describe "try_ntp/1" do
    test "returns unix time from a valid NTP reply" do
      put_ntp_response(@unix + @ntp_epoch_offset)

      assert {:ok, @unix} = rewire(Source, inet: InetOk, gen_udp: UdpReply).try_ntp(10)
    end

    test "falls through servers until one answers" do
      put_ntp_response(@unix + @ntp_epoch_offset)

      assert {:ok, @unix} =
               rewire(Source, inet: InetOnlyCloudflare, gen_udp: UdpReply).try_ntp(10)
    end

    test "fails when hosts don't resolve" do
      assert :error = rewire(Source, inet: InetError, gen_udp: UdpReply).try_ntp(10)
    end

    test "fails when resolving raises" do
      assert :error = rewire(Source, inet: InetRaise, gen_udp: UdpReply).try_ntp(10)
    end

    test "fails when the request can't be sent, and closes the socket" do
      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpSendError).try_ntp(10)
      assert_received :socket_closed
    end

    test "fails when the reply times out, and closes the socket" do
      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpTimeout).try_ntp(10)
      assert_received :socket_closed
    end

    test "fails when the socket exits" do
      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpExit).try_ntp(10)
    end

    test "rejects a truncated reply, and closes the socket" do
      Process.put(:ntp_reply, fn _transmit_timestamp -> <<0::size(40 * 8)>> end)

      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpReply).try_ntp(10)
      assert_received :socket_closed
    end

    test "rejects a reply before the unix epoch" do
      put_ntp_response(@ntp_epoch_offset)

      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpReply).try_ntp(10)
    end
  end

  describe "try_ntp/1 with a server that has no time itself" do
    test "refuses stratum 0" do
      put_ntp_response(@unix + @ntp_epoch_offset, <<0::2, 4::3, 4::3, 0>>)

      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpReply).try_ntp(10)
    end

    test "refuses leap indicator 3" do
      put_ntp_response(@unix + @ntp_epoch_offset, <<3::2, 4::3, 4::3, 2>>)

      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpReply).try_ntp(10)
    end
  end

  describe "try_ntp/1 with packets that may be forged" do
    test "takes them from the asked server's NTP port only" do
      put_ntp_response(@unix + @ntp_epoch_offset)

      assert {:ok, @unix} = rewire(Source, inet: InetOk, gen_udp: UdpReply).try_ntp(10)
      assert_received {:connected, {127, 0, 0, 1}, 123}
    end

    test "asks with a new timestamp every time" do
      put_ntp_response(@unix + @ntp_epoch_offset)
      source = rewire(Source, inet: InetOk, gen_udp: UdpReply)

      assert {:ok, @unix} = source.try_ntp(10)
      assert_received {:asked_with, first}

      assert {:ok, @unix} = source.try_ntp(10)
      refute_received {:asked_with, ^first}
    end

    test "refuses a reply to another request" do
      Process.put(:ntp_reply, fn _transmit_timestamp ->
        ntp_reply(@unix + @ntp_epoch_offset, @synchronised_server, "another!")
      end)

      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpReply).try_ntp(10)
    end

    test "refuses a packet that is not a server's reply" do
      put_ntp_response(@unix + @ntp_epoch_offset, <<0::2, 4::3, 3::3, 2>>)

      assert :error = rewire(Source, inet: InetOk, gen_udp: UdpReply).try_ntp(10)
    end
  end

  describe "read_persisted_time/1" do
    @describetag :tmp_dir

    test "reads a trimmed unix timestamp", %{tmp_dir: dir} do
      path = Path.join(dir, "time")
      File.write!(path, " #{@unix}\n")

      assert DateTime.from_unix!(@unix) == Source.read_persisted_time(path)
    end

    test "returns nil for a missing file", %{tmp_dir: dir} do
      assert nil == dir |> Path.join("missing") |> Source.read_persisted_time()
    end

    test "returns nil for a time past what DateTime takes", %{tmp_dir: dir} do
      path = Path.join(dir, "time")
      File.write!(path, "253402300800")

      assert nil == Source.read_persisted_time(path)
    end

    test "returns nil for garbage content", %{tmp_dir: dir} do
      path = Path.join(dir, "time")
      File.write!(path, "not a time")

      assert nil == Source.read_persisted_time(path)
    end
  end

  test "persist_path/0 defaults to the priv file" do
    assert "priv/timekeeper_time" == Source.persist_path()
  end

  defp put_ntp_response(seconds, header \\ @synchronised_server) do
    Process.put(:ntp_reply, &ntp_reply(seconds, header, &1))
  end

  defp ntp_reply(seconds, header, originate_timestamp) do
    <<header::binary, 0::size(22 * 8), originate_timestamp::binary, 0::64, seconds::32, 0::32>>
  end
end
