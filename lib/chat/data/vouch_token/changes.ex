defmodule Chat.Data.VouchToken.Changes do
  @moduledoc """
  Tells a process of every change of a vouch token row, synced ones included: a
  database trigger sends `NOTIFY vouch_token_changed`.

  A change made while nobody listened, the process restarting or the connection
  down, is not notified again: re-check at start and from time to time.
  """

  @channel "vouch_token_changed"

  @doc """
  Has `{:notification, _, _, #{inspect(@channel)}, _}` sent to the calling process, which
  is linked to the connection
  """
  @spec listen() :: :ok
  def listen do
    {:ok, conn} = Postgrex.Notifications.start_link(listen_opts())
    # `:eventually` while not connected: the listen is replayed once connected
    {_ok_or_eventually, _ref} = Postgrex.Notifications.listen(conn, @channel)

    :ok
  end

  defp listen_opts do
    Chat.Repo.config()
    |> Keyword.take([:hostname, :port, :database, :username, :password, :socket_dir])
    |> Keyword.merge(auto_reconnect: true, sync_connect: false)
  end
end
