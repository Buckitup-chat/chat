defmodule Chat.TimeKeeper.SystemClock do
  @moduledoc """
  The OS clock of a device, set once at boot by `Chat.TimeKeeper` and only
  forward. Where the OS keeps the clock itself (no `:set_time`) it is left alone.
  """

  use Toolbox.OriginLog

  @doc "Sets the OS clock to `time` if that is ahead of it"
  def advance(%DateTime{} = time) do
    case DateTime.compare(time, DateTime.utc_now()) do
      :gt ->
        time
        |> DateTime.shift_zone!("Etc/UTC")
        |> DateTime.to_naive()
        |> NaiveDateTime.truncate(:second)
        |> NaiveDateTime.to_string()
        |> set_system_time()

      _ ->
        :ok
    end
  end

  defp set_system_time(string_time) do
    case Application.get_env(:chat, :set_time, false) do
      true ->
        set_os_clock(string_time)

      false ->
        log(["Set clock to ", string_time, " UTC"], :debug)
        :ok
    end
  end

  defp set_os_clock(string_time) do
    case System.cmd("date", ["-u", "-s", string_time]) do
      {_result, 0} ->
        log(["system clock set to ", string_time, " UTC"], :info)
        :ok

      {message, code} ->
        log(
          [
            "can't set system clock to '",
            string_time,
            "': ",
            Integer.to_string(code),
            " ",
            inspect(message)
          ],
          :error
        )

        :error
    end
  end
end
