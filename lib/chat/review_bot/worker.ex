defmodule Chat.ReviewBot.Worker do
  @moduledoc """
  GenServer for a running review bot. Holds decrypted identity, never exposes secret keys.

  Started with the identity sealed for the server (`Identity.seal_for_server/3`) and
  opens it in `init/1`, so the `WorkerSupervisor` never holds plain keys. Temporary:
  a crashed bot is started again by `Restorer`, at most once per its tick, so one
  crash-looping bot cannot exhaust the supervisor's restart intensity.
  """

  use GenServer, restart: :temporary

  import Tools.GenServerHelpers

  alias Chat.Pq.Ingest
  alias Chat.Pq.ServerIdentity
  alias Chat.ReviewBot.Identity
  alias Chat.ReviewBot.TokenBinder
  alias EnigmaPq

  def start_link(%{bot_hash: bot_hash} = init_arg) do
    GenServer.start_link(__MODULE__, init_arg, name: via(bot_hash))
  end

  def whereis(bot_hash) do
    case Registry.lookup(Chat.ReviewBot.Registry, bot_hash) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  def running?(bot_hash), do: whereis(bot_hash) != nil

  def ingest(bot_hash, mutations) do
    GenServer.call(via(bot_hash), {:ingest, mutations})
  end

  def sign(bot_hash, payload) do
    GenServer.call(via(bot_hash), {:sign, payload})
  end

  def wrap_nonce(bot_hash, nonce) do
    GenServer.call(via(bot_hash), {:wrap_nonce, nonce})
  end

  def unwrap_nonce(bot_hash, nonce_enc) do
    GenServer.call(via(bot_hash), {:unwrap_nonce, nonce_enc})
  end

  def info(bot_hash) do
    GenServer.call(via(bot_hash), :info)
  end

  @bind_timeout 15_000

  @doc "Runs `TokenBinder.bind_in_bot/3` in this bot's process; the mailbox serializes binds."
  def bind(bot_hash, nonce, reviewer_hash) do
    GenServer.call(via(bot_hash), {:bind, nonce, reviewer_hash}, @bind_timeout)
  end

  def verify_auth(bot_hash, bearer) do
    GenServer.call(via(bot_hash), {:verify_auth, bearer})
  end

  # --- Callbacks ---

  @impl true
  def init(%{bot_hash: bot_hash, origin_hash: origin_hash, sealed: sealed}) do
    Process.flag(:sensitive, true)

    case Identity.open_sealed(sealed, ServerIdentity.get().crypt_skey) do
      {:ok, identity, auth_token} ->
        %{
          bot_hash: bot_hash,
          origin_hash: origin_hash,
          identity: identity,
          auth_token: auth_token
        }
        |> ok()

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call({:ingest, mutations}, _from, state) do
    result = Ingest.apply(mutations, Ingest.self_pop(state.identity.sign_skey))
    state |> reply(result)
  end

  def handle_call({:sign, payload}, _from, state) do
    signature = EnigmaPq.sign(payload, state.identity.sign_skey)
    state |> reply(signature)
  end

  def handle_call({:wrap_nonce, nonce}, _from, state) do
    state |> reply(Identity.wrap_nonce(nonce, state.identity.crypt_skey))
  end

  def handle_call({:unwrap_nonce, nonce_enc}, _from, state) do
    state |> reply(Identity.unwrap_nonce(nonce_enc, state.identity.crypt_skey))
  end

  def handle_call({:bind, nonce, reviewer_hash}, _from, state) do
    state
    |> bot_ops()
    |> TokenBinder.bind_in_bot(nonce, reviewer_hash)
    |> then(&reply(state, &1))
  end

  def handle_call(:info, _from, state) do
    state |> reply(%{bot_hash: state.bot_hash, origin_hash: state.origin_hash})
  end

  def handle_call({:verify_auth, _bearer}, _from, %{auth_token: nil} = state) do
    state |> reply({:error, :no_auth_token_configured})
  end

  def handle_call({:verify_auth, bearer}, _from, state) do
    case Plug.Crypto.secure_compare(state.auth_token, bearer) do
      true -> state |> reply(:ok)
      false -> state |> reply({:error, :invalid_auth_token})
    end
  end

  # `:sensitive` hides state from tracing only; `:sys.get_status` and crash reports still need this.
  @impl true
  def format_status(status) do
    Map.update(status, :state, :redacted, fn
      %{identity: _} = state -> %{state | identity: :redacted, auth_token: :redacted}
      other -> other
    end)
  end

  # Closures over the identity; only ever called within this process
  defp bot_ops(%{identity: identity} = state) do
    %{
      bot_hash: state.bot_hash,
      origin_hash: state.origin_hash,
      sign: &EnigmaPq.sign(&1, identity.sign_skey),
      wrap_nonce: &Identity.wrap_nonce(&1, identity.crypt_skey),
      unwrap_nonce: &Identity.unwrap_nonce(&1, identity.crypt_skey),
      ingest: &Ingest.apply(&1, Ingest.self_pop(identity.sign_skey))
    }
  end

  defp via(bot_hash), do: {:via, Registry, {Chat.ReviewBot.Registry, bot_hash}}
end
