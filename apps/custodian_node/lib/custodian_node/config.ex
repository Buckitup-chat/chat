defmodule CustodianNode.Config do
  @moduledoc """
  What the node's release reads from env at boot.

  | Variable | Default |
  |---|---|
  | `CHAIN_ID`, `RPC_URL`, `SECRET_RECOVERY_ADDRESS`: the deployment, as chat's | none, required |
  | `RECOVERY_NODE_OWNER`: the `user_hash` whose endorsement it takes | none, required |
  | `RECOVERY_NODE_DIR`: its key store, a directory only its OS user reads | none, required |
  | `RECOVERY_NODE_PORT`: the localhost port it listens on | `4401` |
  | `DATABASE_URL`, `POOL_SIZE`: its Postgres role (`config/runtime.exs`) | none, required; `10` |

  An empty variable counts as unset; a missing or a malformed one fails the
  boot with its name.
  """

  alias Custodian.Host

  @type t :: %{
          deployment: Host.deployment(),
          owner: String.t(),
          dir: Path.t(),
          port: :inet.port_number()
        }

  @default_port "4401"

  @doc "The config `env` gives, as `System.get_env/0` returns it"
  @spec read!(%{String.t() => String.t()}) :: t()
  def read!(env) do
    %{
      deployment: %{
        chain_id: integer!(env, "CHAIN_ID", 1..9_007_199_254_740_991),
        rpc_url: valid!(env, "RPC_URL", &http_url?/1, "an http or https URL with a host"),
        contract: valid!(env, "SECRET_RECOVERY_ADDRESS", &address?/1, "0x and 40 hex digits")
      },
      owner: valid!(env, "RECOVERY_NODE_OWNER", &user_hash?/1, "u_ and 128 lowercase hex digits"),
      dir: get!(env, "RECOVERY_NODE_DIR"),
      port: integer!(env, "RECOVERY_NODE_PORT", 1..65_535, @default_port)
    }
  end

  defp get!(env, name, default \\ nil) do
    case env |> Map.get(name, "") |> String.trim() do
      "" -> default || raise ArgumentError, "#{name} must be set"
      value -> value
    end
  end

  defp integer!(env, name, first..last//_ = range, default \\ nil) do
    with {number, ""} <- env |> get!(name, default) |> Integer.parse(),
         true <- number in range do
      number
    else
      _ -> raise ArgumentError, "#{name} must be an integer from #{first} to #{last}"
    end
  end

  defp valid!(env, name, valid?, hint) do
    value = get!(env, name)
    if valid?.(value), do: value, else: raise(ArgumentError, "#{name} must be #{hint}")
  end

  defp http_url?(value) do
    case URI.parse(value) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] -> host not in [nil, ""]
      _ -> false
    end
  end

  defp address?(value), do: value =~ ~r/\A0x[0-9a-fA-F]{40}\z/
  defp user_hash?(value), do: value =~ ~r/\Au_[0-9a-f]{128}\z/
end
