defmodule Chat.Recovery.OwnerProof do
  @moduledoc """
  Proof that whoever asks owns the wallet asked about: an EIP-191 signature by
  that wallet over a text naming it, what it is for and a recent `ts`. The texts
  are those of the TypeScript backend's notifications (`proof.ts` in
  `backitup-recovery-backend/src/notifications`), so one signature serves
  either server:
  - `:read` reads alerts and lists subscriptions;
  - `{:subscribe, kind, target}` binds a subscription to its channel and target;
  - `{:unsubscribe, id}` names the one subscription it removes, so a read proof
    captured in flight cannot silence the veto path;
  - `:link` buys a one-time Telegram link.

  Recovery alerts say when an account is being recovered, the moment an
  attacker wants to know of, so reading them costs a signature from the wallet.

  A `ts` up to 30 seconds ahead of this server's clock passes, as at
  `Custodian.Store.Nonces`: Nerves devices have no RTC. The TypeScript backend
  allows no skew, so every proof it takes passes here too.

  The proof travels in a GET query: our logs filter `sig`, but proxy logs
  still see the URL. That is the cost of the TypeScript wire form.
  """

  alias Chat.Recovery.Eth.Personal
  alias Chat.TimeKeeper

  @max_age 300
  @skew 30

  @type purpose ::
          :read | :link | {:subscribe, String.t(), String.t()} | {:unsubscribe, String.t()}

  @doc "The text the wallet signs to read its notifications at `ts`"
  @spec read_message(String.t(), integer()) :: String.t()
  def read_message(wallet, ts), do: message(:read, wallet, ts)

  @doc "The text the wallet signs for `purpose` at `ts`"
  @spec message(purpose(), String.t(), integer()) :: String.t()
  def message(purpose, wallet, ts) do
    {action, lines} =
      case purpose do
        :read -> {"read", []}
        :link -> {"link", ["channel: telegram"]}
        {:subscribe, kind, target} -> {"subscribe", ["channel: #{kind}", "target: #{target}"]}
        {:unsubscribe, id} -> {"unsubscribe", ["id: #{id}"]}
      end

    ["Backitup notifications #{action}", "wallet: #{String.downcase(wallet)}"]
    |> Enum.concat(lines)
    |> Enum.concat(["ts: #{ts}"])
    |> Enum.join("\n")
  end

  @doc "`check/4` of the read text"
  @spec check_read(String.t(), integer(), String.t()) :: :ok | {:error, String.t()}
  def check_read(wallet, ts, sig), do: check(:read, wallet, ts, sig)

  @doc """
  `:ok` when `sig` is `wallet`'s over the text of `purpose` for `ts`, and `ts`
  is at most #{@max_age} seconds old and at most #{@skew} seconds ahead of this
  server's clock. Otherwise the reason, in the TypeScript backend's words.
  """
  @spec check(purpose(), String.t(), integer(), String.t()) :: :ok | {:error, String.t()}
  def check(purpose, wallet, ts, sig) do
    with :ok <- check_freshness(ts, TimeKeeper.now_unix()) do
      check_signature(message(purpose, wallet, ts), wallet, sig)
    end
  end

  defp check_freshness(ts, now) do
    age = now - ts

    cond do
      age < -@skew -> {:error, "ts is in the future"}
      age > @max_age -> {:error, "stale proof (age #{age}s, max #{@max_age}s)"}
      true -> :ok
    end
  end

  defp check_signature(message, wallet, sig) do
    owner = String.downcase(wallet)

    case Personal.recover_address(message, sig) do
      {:ok, ^owner} -> :ok
      {:ok, _other} -> {:error, "signature does not match the wallet"}
      {:error, :invalid_signature} -> {:error, "bad signature"}
    end
  end
end
