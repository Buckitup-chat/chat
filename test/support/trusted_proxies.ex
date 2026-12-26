defmodule Chat.Test.TrustedProxies do
  @moduledoc "Reverse proxies `ChatWeb.Utils.ClientIp` believes, for tests that are not async"

  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc "Trusts `proxies` (address strings) for the calling test, restored after it"
  def trust_proxies(proxies) do
    previous = Application.fetch_env(:chat, :trusted_proxies)
    Application.put_env(:chat, :trusted_proxies, proxies)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:chat, :trusted_proxies, value)
        :error -> Application.delete_env(:chat, :trusted_proxies)
      end
    end)
  end
end
