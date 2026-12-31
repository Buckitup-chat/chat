defmodule Custodian.Request do
  @moduledoc """
  What the signed requests of node protocol v3 share: the checks of their
  fields, and how a failing chain or store becomes an answer
  (`pq_recovery_services` § Endpoints, messages and gates).
  """

  use Toolbox.OriginLog

  alias Custodian.Store

  # Bytes: a grapheme or a character may take any number of them
  @max_nonce 128
  # `r‖s‖v` as `0x` hex
  @max_sig 132
  # The `ts` column is a BIGINT
  @max_ts 9_223_372_036_854_775_807
  @max_ts_digits 19

  @doc "A secret id: `0x` and 32 bytes of hex, in either case"
  @spec secret_id?(term()) :: boolean()
  def secret_id?(id), do: is_binary(id) and id =~ ~r/\A0x[0-9a-fA-F]{64}\z/

  @doc "An address: `0x` and 20 bytes of hex, in either case"
  @spec address?(term()) :: boolean()
  def address?(address), do: is_binary(address) and address =~ ~r/\A0x[0-9a-fA-F]{40}\z/

  @doc """
  A nonce and a signature a request can carry. Both are measured here, before
  anything is hashed: Keccak-256 is pure Elixir and slow on a long message.
  Postgres stores no NUL in a text.
  """
  @spec nonce_and_sig?(term(), term()) :: boolean()
  def nonce_and_sig?(nonce, sig) do
    is_binary(nonce) and byte_size(nonce) in 1..@max_nonce and
      not String.contains?(nonce, <<0>>) and
      is_binary(sig) and byte_size(sig) in 1..@max_sig
  end

  @doc "The request's `ts`, unix seconds, as a number or its digits. Signed too, so bounded."
  @spec parse_ts(term()) :: {:ok, non_neg_integer()} | :error
  def parse_ts(ts) do
    case ts do
      ts when is_integer(ts) and ts in 0..@max_ts -> {:ok, ts}
      "" <> digits when byte_size(digits) <= @max_ts_digits -> parse_digits(digits)
      _ -> :error
    end
  end

  defp parse_digits(digits) do
    case Integer.parse(digits) do
      {ts, ""} when ts in 0..@max_ts -> {:ok, ts}
      _ -> :error
    end
  end

  @doc """
  Spends a request's nonce: `:stale`, `:future` and `:nonce_used` refuse it
  (`401`), a store that does not answer cannot answer now (`503`).
  """
  @spec spend(String.t(), integer()) ::
          :ok
          | {:error, :refused, :stale | :future | :nonce_used}
          | {:error, :not_running, :store_unavailable}
  def spend(nonce, ts) do
    case with_store(fn -> Store.claim_nonce(nonce, ts) end) do
      :ok -> :ok
      {:error, :used} -> {:error, :refused, :nonce_used}
      {:error, reason} when reason in [:stale, :future] -> {:error, :refused, reason}
      unavailable -> unavailable
    end
  end

  @doc """
  A chain read's failure as the node answers it: an unreachable chain means it
  cannot answer now (`503`), a nonsense answer is `:chain_bad_answer` (`502`).
  """
  @spec chain_error({:error, term()} | {:error, :not_running, term()}) ::
          {:error, :not_running, atom()} | {:error, :refused, :chain_bad_answer}
  def chain_error(error) do
    case error do
      {:error, :unreachable} -> {:error, :not_running, :chain_unreachable}
      {:error, :bad_answer} -> {:error, :refused, :chain_bad_answer}
      {:error, :not_running, _} -> error
    end
  end

  @doc """
  Runs `answer`, the steps after a request spent its nonce. When the node
  cannot answer now (`503`), gives the nonce back, so the same signed request
  may be sent again. A refusal keeps it spent, as in the TypeScript node.
  """
  @spec give_back_unless_answered(String.t(), integer(), (-> result)) :: result
        when result: term()
  def give_back_unless_answered(nonce, ts, answer) do
    with {:error, :not_running, _} = unavailable <- answer.() do
      with_store(fn -> Store.release_nonce(nonce, ts) end)
      unavailable
    end
  end

  @doc """
  Runs `fun` on the store. A full disk, a stopped Postgres or a repo not
  started is not the caller's fault: `503`, and the reason in the log.
  """
  @spec with_store((-> result)) :: result | {:error, :not_running, :store_unavailable}
        when result: term()
  def with_store(fun) do
    fun.()
  rescue
    e ->
      ["store unavailable: ", Exception.format(:error, e, __STACKTRACE__)] |> log(:error)
      {:error, :not_running, :store_unavailable}
  catch
    :exit, reason ->
      ["store unavailable: ", inspect(reason)] |> log(:error)
      {:error, :not_running, :store_unavailable}
  end
end
