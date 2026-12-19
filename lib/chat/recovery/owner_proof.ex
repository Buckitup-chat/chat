defmodule Chat.Recovery.OwnerProof do
  @moduledoc """
  Proof that whoever asks owns the wallet asked about: an EIP-191 signature by
  that wallet over a text naming it and a recent `ts`. The text is that of the
  TypeScript backend's notifications read (`readMessage` in
  `backitup-recovery-backend/src/notifications/proof.ts`), so one signature
  serves either server.

  Recovery alerts say when an account is being recovered, the moment an
  attacker wants to know of, so reading them costs a signature from the wallet.
  """

  alias Chat.Recovery.Eth.Personal
  alias Chat.TimeKeeper

  @max_age 300

  @doc "The text the wallet signs to read its notifications at `ts`"
  @spec read_message(String.t(), integer()) :: String.t()
  def read_message(wallet, ts),
    do: "Backitup notifications read\nwallet: #{String.downcase(wallet)}\nts: #{ts}"

  @doc """
  `:ok` when `sig` is `wallet`'s over the read text for `ts`, and `ts` is at
  most #{@max_age} seconds old and not ahead of this server's clock. Otherwise
  the reason, in the TypeScript backend's words.
  """
  @spec check_read(String.t(), integer(), String.t()) :: :ok | {:error, String.t()}
  def check_read(wallet, ts, sig) do
    with :ok <- check_freshness(ts, TimeKeeper.now_unix()) do
      check_signature(read_message(wallet, ts), wallet, sig)
    end
  end

  defp check_freshness(ts, now) do
    age = now - ts

    cond do
      age < 0 -> {:error, "ts is in the future"}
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
