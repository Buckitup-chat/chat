defmodule ChatWeb.MainLive.Page.AdminPanelRouter do
  @moduledoc "Route admin panel events"

  alias ChatWeb.MainLive.Modals
  alias ChatWeb.MainLive.Page.AdminPanel

  #
  # LiveView events
  #

  def event(socket, event) do
    case event do
      {"wifi-submit", %{"ssid" => ssid, "password" => password}} ->
        socket |> AdminPanel.set_wifi(ssid |> String.trim(), password |> String.trim())

      {"show-user-invite-modal", %{"hash" => hash}} ->
        socket
        |> AdminPanel.show_user_invite_modal(hash |> decode, Modals.ConfirmInviteToAdminRoom)

      {"confirm-user-invite", %{"hash" => hash}} ->
        socket |> AdminPanel.confirm_user_invite(hash |> decode)

      {"remove-user", %{"hash" => hash}} ->
        socket |> AdminPanel.remove_user(hash |> decode)

      {"remove-room", %{"hash" => hash}} ->
        socket |> AdminPanel.remove_room(hash |> decode)

      {"device-log", _} ->
        socket |> AdminPanel.request_log()

      {"unmount-main", _} ->
        socket |> AdminPanel.unmount_main()

      {"toggle-gpio24-impendance", _} ->
        socket |> AdminPanel.toggle_gpio24_impendance()

      {"upgrade-firmware", _} ->
        socket |> AdminPanel.upgrade_firmware()

      {"github-upgrade-firmware", _} ->
        socket |> AdminPanel.github_upgrade_firmware()
    end
  end

  #
  # Internal events
  #

  def info(socket, message) do
    # Logger.warn("Chat receives: " <> inspect(message, pretty: true))

    case message do
      {:error, reason} ->
        socket |> AdminPanel.show_error(reason)

      {:wifi_settings, settings} ->
        socket |> AdminPanel.show_wifi_settings(settings)

      {:updated_wifi_settings, _} ->
        socket |> AdminPanel.confirm_wifi_updated()

      lan_msg
      when elem(lan_msg, 0) in [:lan_ip, :lan_profile, :lan_known_profiles, :updated_lan_profile] ->
        handle_lan_message(socket, lan_msg)

      {:device_log, log} ->
        socket |> AdminPanel.render_device_log(log)

      {:internal_db_unavailable, status} ->
        socket |> AdminPanel.show_internal_db_unavailable(status)

      {:unmounted_main, _} ->
        socket

      # For `Chat.Recovery.Connectivity`, nothing to show here
      {:internet, _} ->
        socket

      :refresh_rooms_and_users ->
        socket |> AdminPanel.refresh_rooms_and_users()

      {:gpio24_impedance_status, value} ->
        socket |> AdminPanel.set_gpio24_impedance_status(value)

      {:connect_to_weight_sensor, device_params, opts} ->
        socket |> AdminPanel.connect_to_weight_sensor(device_params, opts)

      {:weight_sensor_connection, status} ->
        socket |> AdminPanel.weight_sensor_connection_status(status)

      :upgrade_firmware_confirmation ->
        socket |> AdminPanel.upgrade_firmware_confirmation()

      {:github_upgrade_firmware_confirmation, release} ->
        socket |> AdminPanel.github_upgrade_firmware_confirmation(release)

      :firmware_upgraded ->
        socket |> AdminPanel.notify_firmware_upgraded()

      {:firmware_upgrade, {:error, reason}} ->
        socket |> AdminPanel.firmware_upgrade_failed(reason)

      {:create_cargo_user, data} ->
        socket |> AdminPanel.create_cargo_user(data)

      {:network_source_status, source_id, status} ->
        socket |> AdminPanel.send_network_source_list_update(source_id, status)

      {:electric_sync_status, peer_url, shape, status} ->
        socket |> AdminPanel.send_electric_sync_update(peer_url, shape, status)

      {:github_firmware_upgrade, _} = message ->
        socket |> AdminPanel.github_firmware_upgrade_response(message)
    end
  end

  defp handle_lan_message(socket, message) do
    case message do
      {:lan_ip, ip} -> AdminPanel.update_lan_settings(ip: ip)
      {:lan_profile, profile} -> AdminPanel.update_lan_settings(profile: profile)
      {:lan_known_profiles, list} -> AdminPanel.update_lan_settings(known_profiles: list)
      {:updated_lan_profile, :ok} -> :noop
    end

    socket
  end

  defp decode(x), do: Base.decode16!(x, case: :lower)
end
