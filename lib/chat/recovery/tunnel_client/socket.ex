defmodule Chat.Recovery.TunnelClient.Socket do
  @moduledoc """
  A client WebSocket on `Mint.WebSocket`, in the owning process: its TCP or
  TLS messages come to that process, which passes them to `stream/2`.
  """

  defstruct [:conn, :ref, :websocket, :status, headers: [], early: ""]

  @type t :: %__MODULE__{}
  @type dial :: {:http | :https, String.t() | :inet.ip_address(), :inet.port_number()}

  @doc "Connects to `dial` and asks to upgrade `path`; the upgrade completes in `stream/2`"
  @spec connect(dial(), String.t(), timeout()) :: {:ok, t()} | {:error, term()}
  def connect({scheme, address, port}, path, timeout) do
    ws_scheme =
      case scheme do
        :https -> :wss
        :http -> :ws
      end

    transport_opts = [timeout: timeout]

    with {:ok, conn} <-
           Mint.HTTP.connect(scheme, address, port,
             protocols: [:http1],
             transport_opts: transport_opts
           ),
         {:upgrade, {:ok, conn, ref}, _conn} <-
           {:upgrade, Mint.WebSocket.upgrade(ws_scheme, conn, path, []), conn} do
      {:ok, %__MODULE__{conn: conn, ref: ref}}
    else
      {:upgrade, {:error, conn, reason}, _conn} ->
        Mint.HTTP.close(conn)
        {:error, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Takes a message of the owning process. `{:ok, socket, frames}` with the
  frames it completed, `:unknown` when the message is not this socket's.
  """
  @spec stream(t(), term()) :: {:ok, t(), list()} | {:error, t(), term()} | :unknown
  def stream(socket, message) do
    case Mint.WebSocket.stream(socket.conn, message) do
      {:ok, conn, responses} -> %{socket | conn: conn} |> take(responses, [])
      {:error, conn, reason, _responses} -> {:error, %{socket | conn: conn}, reason}
      :unknown -> :unknown
    end
  end

  defp take(socket, [], frames), do: {:ok, socket, frames}

  defp take(%{ref: ref} = socket, [response | rest], frames) do
    case response do
      {:status, ^ref, status} ->
        %{socket | status: status} |> take(rest, frames)

      {:headers, ^ref, headers} ->
        %{socket | headers: socket.headers ++ headers} |> take(rest, frames)

      # Frames that came with the upgrade's response come before its `:done`
      {:done, ^ref} ->
        socket
        |> complete_upgrade()
        |> then(&take_after(&1, [{:data, ref, socket.early} | rest], frames))

      {:data, ^ref, data} when socket.websocket == nil ->
        %{socket | early: socket.early <> data} |> take(rest, frames)

      {:data, ^ref, ""} ->
        take(socket, rest, frames)

      {:data, ^ref, data} ->
        socket |> decode_frames(data) |> then(&take_after(&1, rest, frames))

      _ ->
        take(socket, rest, frames)
    end
  end

  defp take_after({:ok, socket, new}, rest, frames), do: take(socket, rest, frames ++ new)
  defp take_after({:error, _socket, _reason} = error, _rest, _frames), do: error

  defp complete_upgrade(socket) do
    case Mint.WebSocket.new(socket.conn, socket.ref, socket.status, socket.headers) do
      {:ok, conn, websocket} -> {:ok, %{socket | conn: conn, websocket: websocket, early: ""}, []}
      {:error, conn, reason} -> {:error, %{socket | conn: conn}, reason}
    end
  end

  defp decode_frames(socket, data) do
    case Mint.WebSocket.decode(socket.websocket, data) do
      {:ok, websocket, frames} -> {:ok, %{socket | websocket: websocket}, frames}
      {:error, websocket, reason} -> {:error, %{socket | websocket: websocket}, reason}
    end
  end

  @doc "Sends `frame`, e.g. `{:text, json}` or `{:ping, \"\"}`, once upgraded"
  @spec send_frame(t(), Mint.WebSocket.frame()) :: {:ok, t()} | {:error, t(), term()}
  def send_frame(%{websocket: nil} = socket, _frame), do: {:error, socket, :not_upgraded}

  def send_frame(socket, frame) do
    with {:encode, {:ok, websocket, data}, _socket} <-
           {:encode, Mint.WebSocket.encode(socket.websocket, frame), socket},
         socket = %{socket | websocket: websocket},
         {:stream, {:ok, conn}, _socket} <-
           {:stream, Mint.WebSocket.stream_request_body(socket.conn, socket.ref, data), socket} do
      {:ok, %{socket | conn: conn}}
    else
      {:encode, {:error, websocket, reason}, socket} ->
        {:error, %{socket | websocket: websocket}, reason}

      {:stream, {:error, conn, reason}, socket} ->
        {:error, %{socket | conn: conn}, reason}
    end
  end

  @doc "Closes with `1000` if it can, then drops the connection"
  @spec close(t()) :: :ok
  def close(socket) do
    _ = send_frame(socket, {:close, 1000, ""})
    {:ok, _conn} = Mint.HTTP.close(socket.conn)

    :ok
  end
end
