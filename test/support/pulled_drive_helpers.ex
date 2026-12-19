defmodule Chat.Test.PulledDriveHelpers do
  @moduledoc """
  A storage unit whose PG repo is not running — stands for a pulled USB drive.

  `setup_pulled_drive/1` registers the never-started `GoneRepo` for unit id
  `"unit_gone"` in the `Chat.Storage` repos config and puts the unit in the
  test context as `:gone`. The config is restored on exit.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  alias Chat.Storage.Unit

  defmodule GoneRepo do
    @moduledoc "Never started: any query raises like a repo of a pulled drive."
    use Ecto.Repo, otp_app: :chat, adapter: Ecto.Adapters.Postgres
  end

  def setup_pulled_drive(_context) do
    env = Application.fetch_env!(:chat, Chat.Storage)
    repos = env |> Keyword.get(:repos, %{}) |> Map.put("unit_gone", GoneRepo)
    Application.put_env(:chat, Chat.Storage, Keyword.put(env, :repos, repos))
    on_exit(fn -> Application.put_env(:chat, Chat.Storage, env) end)

    %{gone: %Unit{id: "unit_gone", role: :backup, root: System.tmp_dir!(), system_id: "sys_gone"}}
  end
end
