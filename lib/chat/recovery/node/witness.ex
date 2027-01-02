defmodule Chat.Recovery.Node.Witness do
  @moduledoc """
  The owner's vouch for the KeyWitnessBot, without which this server runs no
  custodian node (`pq_recovery_services` § The owner's endorsement): a server
  that holds key shares must be able to alert their owners.

  The owner itself vouches for the bot to write each shape of
  `Chat.Pq.KeyWitnessBot.shapes/0` here; a chain through others does not count, a
  wider vouch does. Required in every access mode.

  - `check/0` asks the database. A deposit, a release or an endorsement goes by
    nothing else: while the database gives no answer it is refused;
  - `refresh/0` asks and keeps the answer, for `Witness.Watcher` and an endorsement;
  - `known/0` is the last kept answer. The connectivity switch and the read routes
    go by it, so a restart of Postgres does not stop the node;
  - `Witness.Watcher` checks when a vouch for the bot is written or the Default
    unit switches, and has the switch start or stop the node;
  - `guard/3` keeps a request from a node that lacks the vouch.
  """

  use Toolbox.OriginLog

  alias Chat.Data.VouchToken
  alias Chat.DeviceId
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Pq.OwnerBootstrap
  alias Custodian.Endorsement
  alias Custodian.Host

  @key __MODULE__

  @typedoc "`:unknown` while the database has given no answer about this owner"
  @type vouch :: :vouched | :not_vouched | :unknown

  @type missing ::
          {:error, :refused, :witness_not_vouched}
          | {:error, :not_running, :witness_not_vouched | Custodian.reason()}

  @doc "Whether the owner vouches for the bot now, `:unknown` if the database gives no answer"
  @spec check() :: vouch()
  def check do
    {_owner, vouch} = ask_about_owner()

    vouch
  end

  @doc "`check/0` that keeps its answer for `known/0`, unless a later check has kept one"
  @spec refresh() :: vouch()
  def refresh do
    asked_at = System.unique_integer([:monotonic])
    {owner, vouch} = ask_about_owner()
    if vouch != :unknown, do: keep(owner, vouch, asked_at)

    vouch
  end

  defp ask_about_owner do
    case OwnerBootstrap.owner() do
      nil -> {nil, :not_vouched}
      %{user_hash: owner} -> {owner, ask(owner)}
    end
  rescue
    error -> check_failed(inspect(error.__struct__))
  catch
    :exit, reason -> check_failed(inspect(reason))
  end

  @doc "The last kept answer about the present owner"
  @spec known() :: vouch()
  def known do
    with %{user_hash: owner} <- OwnerBootstrap.owner(),
         {^owner, vouch, _asked_at} <- :persistent_term.get(@key, :none) do
      vouch
    else
      nil -> :not_vouched
      _ -> :unknown
    end
  end

  defp ask(owner) do
    bot = KeyWitnessBot.user_hash()

    if Enum.all?(KeyWitnessBot.shapes(), &vouched?(owner, bot, &1)),
      do: :vouched,
      else: :not_vouched
  end

  # Only the owner's own vouch: a chain of one
  defp vouched?(owner, bot, shape) do
    scope = "device.#{DeviceId.id()}.storage.write.#{shape}"

    VouchToken.chain_distance(owner, bot, scope, 1) == {:ok, 1}
  end

  # A slow check may end after one that was asked later, whose answer is newer
  defp keep(owner, vouch, asked_at) do
    keep_newest = fn ->
      case :persistent_term.get(@key, :none) do
        {_owner, _vouch, kept_at} when kept_at > asked_at -> :ok
        _ -> :persistent_term.put(@key, {owner, vouch, asked_at})
      end
    end

    :global.trans({@key, self()}, keep_newest, [node()])
  end

  defp check_failed(reason) do
    ["the KeyWitnessBot's vouch is not checked: ", reason] |> log(:warning)

    {nil, :unknown}
  end

  @doc """
  Runs `run` for `op` of the node in `mode` if the vouch allows, or answers why not:

  - an endorsement is refused without the vouch, and the stored one stays;
  - a deposit or a release reaches no node without it, not even one about to stop;
  - all three answer `:store_unavailable` while the database cannot confirm it;
  - `:info` and, of a node in the chat VM, the other reads say that the vouch is
    what the node lacks.
  """
  @spec guard(Custodian.op(), :vm | :proxy, (-> Custodian.result())) ::
          Custodian.result() | missing()
  def guard(op, mode, run) do
    case {op, mode} do
      {:draft, _} -> run.()
      {:endorse, _} -> guard_endorsement(mode, run)
      {_, _} when op in [:deposit, :release] -> guard_shares(mode, run)
      {:info, :proxy} -> guard_proxied_info(run)
      {_, :proxy} -> run.()
      {_, :vm} -> guard_read(run)
    end
  end

  defp guard_endorsement(mode, run) do
    if mode == :vm and not Endorsement.allowed?(),
      do: run.(),
      else: run_vouched(refresh(), run, {:error, :refused, :witness_not_vouched})
  end

  defp guard_shares(mode, run),
    do: run_vouched(check(), run, {:error, :not_running, down_reason(mode)})

  defp run_vouched(vouch, run, refusal) do
    case vouch do
      :vouched -> run.()
      :not_vouched -> refusal
      :unknown -> {:error, :not_running, :store_unavailable}
    end
  end

  # The node in its own process knows nothing of the vouch, and says itself
  # when it is not endorsed
  defp guard_proxied_info(run) do
    case run.() do
      {:ok, descriptor} = answer when not is_map_key(descriptor, "reason") ->
        guard_answer(checked_or_known(), answer)

      answer ->
        answer
    end
  end

  defp checked_or_known do
    with :unknown <- check(), do: known()
  end

  defp guard_answer(:not_vouched, _answer), do: {:error, :not_running, :witness_not_vouched}
  defp guard_answer(_vouch, answer), do: answer

  defp guard_read(run) do
    if known() == :not_vouched and down_reason(:vm) == :witness_not_vouched,
      do: {:error, :not_running, :witness_not_vouched},
      else: run.()
  end

  # As `Custodian.call/2` orders them: the vouch is named once it alone is missing
  defp down_reason(:proxy), do: :witness_not_vouched

  defp down_reason(:vm) do
    cond do
      not Endorsement.allowed?() -> :disabled
      not Host.online?() -> :offline
      not Endorsement.in_force?() -> :not_endorsed
      true -> :witness_not_vouched
    end
  end
end
