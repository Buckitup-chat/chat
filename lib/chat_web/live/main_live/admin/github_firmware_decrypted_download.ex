defmodule ChatWeb.MainLive.Admin.GithubFirmwareDecryptedDownload do
  @moduledoc """
  "Download decrypted" flow of `GithubFirmwareUpgradeForm`: maps the events of
  `Chat.Firmware.Download.run/2` onto the form's `:decrypting` / `:decrypted` substeps.

  Leaving with Back revokes the token, so the plain file does not wait for expiry.
  Events of a run the admin already left are dropped, and so is its file.
  """

  import Phoenix.Component, only: [assign: 3]

  alias Chat.Firmware.DownloadTokens
  alias ChatWeb.MainLive.Admin.FirmwareError

  @doc "Applies an event of `Chat.Firmware.Download.run/2` started from the form."
  def handle(socket, event) do
    case {event, socket.assigns.substep} do
      {{:ok, token}, :decrypting} ->
        socket
        |> assign(:substep, :decrypted)
        |> assign(:download_token, token)

      {{:ok, token}, _left} ->
        DownloadTokens.drop(token)
        socket

      {_event, substep} when substep != :decrypting ->
        socket

      {{:progress, percent}, _} ->
        socket |> assign(:download_progress, percent)

      {{:error, reason}, _} ->
        socket
        |> assign(:substep, :error)
        |> assign(:error_message, FirmwareError.download_message(reason))
    end
  end

  @doc "Back from `:decrypting` or `:decrypted`."
  def back(socket) do
    socket
    |> tap(&DownloadTokens.drop(&1.assigns.download_token))
    |> assign(:substep, :ready)
    |> assign(:download_token, nil)
  end
end
