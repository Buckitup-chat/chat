defmodule Chat.Pq.KeyWitnessBot do
  @moduledoc """
  The server's second identity, `KeyWitnessBot_<device_id>`, which only sends
  recovery alerts (`pq_recovery_services` § KeyWitnessBot).

  Not the SyncBot (`Chat.Pq.ServerIdentity`): the key that writes to users must
  not be the key with sync access. Its keypair is its own, made on first start
  and kept in AdminDB. The secret keys do not leave this process: it signs and
  derives on request.

  - `KeyWitnessBot.Card` stores its `user_card`;
  - `KeyWitnessBot.Dialog` writes its messages.

  It passes the write gate like any user, so in `guarded` and `trust` it needs
  the owner's vouches for the shapes of `shapes/0`.
  """

  use GenServer
  use Toolbox.OriginLog

  alias Chat.AdminDb
  alias Chat.Data.Types.UserHash
  alias Chat.Data.User
  alias Chat.DeviceId
  alias Chat.Pq.WriteGate

  @key :pq_key_witness_bot
  @shapes [:dialog_keys, :dialog_messages]

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The shapes the bot writes"
  @spec shapes() :: [atom()]
  def shapes, do: @shapes

  @spec name() :: String.t()
  def name, do: "KeyWitnessBot_#{DeviceId.id()}"

  @spec sign_pkey() :: binary()
  def sign_pkey, do: GenServer.call(__MODULE__, :sign_pkey)

  @spec user_hash() :: String.t()
  def user_hash, do: sign_pkey() |> EnigmaPq.hash() |> UserHash.from_binary()

  @doc "What clients are told of the bot, to recognize its messages and to vouch for it"
  @spec public() :: %{user_hash: String.t(), sign_pkey: String.t()}
  def public do
    %{user_hash: user_hash(), sign_pkey: Base.encode64(sign_pkey(), padding: false)}
  end

  # The guards keep a bad value out of this process: a crash there would log the
  # secret keys with the arguments of the failed call
  @spec sign(binary()) :: binary()
  def sign(payload) when is_binary(payload), do: GenServer.call(__MODULE__, {:sign, payload})

  @doc "The key of the bot's messages to `peer_hash` (`pq_dialogs` § Key derivation)"
  @spec message_key(String.t()) :: binary()
  def message_key(peer_hash) when is_binary(peer_hash),
    do: GenServer.call(__MODULE__, {:message_key, peer_hash})

  @doc "A freshly signed `user_card` of the bot"
  def card, do: GenServer.call(__MODULE__, :card)

  @doc "Whether this server's write gate lets the bot write its messages"
  @spec can_write?() :: boolean()
  def can_write? do
    user_hash = user_hash()

    Enum.all?(@shapes, &(WriteGate.check_access(user_hash, &1) == :ok))
  end

  @impl true
  def init(_opts), do: {:ok, load_or_generate()}

  @impl true
  def handle_call(request, _from, identity) do
    reply =
      case request do
        :sign_pkey -> identity.sign_pkey
        :card -> identity |> Map.put(:name, name()) |> User.extract_pq_card()
        {:sign, payload} -> EnigmaPq.sign(payload, identity.sign_skey)
        {:message_key, peer_hash} -> derive_message_key(identity, peer_hash)
      end

    {:reply, reply, identity}
  end

  # Crash reports and `:sys.get_status` must not show the secret keys
  @impl true
  def format_status(status), do: Map.replace(status, :state, :redacted)

  defp derive_message_key(identity, peer_hash) do
    [identity.sign_skey, identity.crypt_skey, peer_hash]
    |> IO.iodata_to_binary()
    |> EnigmaPq.hkdf_derive("buckitup/dialog-mk/v1", "dialog-mk")
  end

  defp load_or_generate do
    with nil <- AdminDb.get(@key) do
      name()
      |> User.generate_pq_identity()
      |> tap(fn identity ->
        AdminDb.put(@key, identity)
        log("KeyWitnessBot identity generated", :info)
      end)
    end
  end
end
