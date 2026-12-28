# One chat instance of the recovery acceptance stack (README.md beside this file).
#
# Boots the dev build without mix, in the current directory and on a database of
# its own. Several run at once, and none touches the developer's data. With
# `RUN_NODE` it then gets an owner, the owner's vouches for the
# KeyWitnessBot, and an endorsement posted as the owner's client would post it.
#
# Env, besides what `Chat.Recovery.Config` reads:
#   CHAT_DIR                    the chat checkout
#   INSTANCE_HOST, PORT         the https name and port
#   PG_PORT, PG_DATABASE        its Postgres
#   TLS_CERT, TLS_KEY, TLS_CA   PEM files
#   NODE_GATEWAYS               `host:port`s of the gateways its node uses, by spaces
#   RUN_NODE                    `true` to own and endorse a node

env! = &System.fetch_env!/1
chat_dir = env!.("CHAT_DIR")
host = env!.("INSTANCE_HOST")
port = "PORT" |> env!.() |> String.to_integer()

chat_dir
|> Path.join("config/config.exs")
|> Config.Reader.read!(env: :dev, target: :host)
|> Config.Reader.merge(
  # Shapes are not under test, and each Electric takes a replication slot
  phoenix_sync: [mode: :disabled],
  logger: [level: :info],
  chat: [
    # `[]` would remove neither: the dev config's lists are merged with it. The
    # live reload plug fails on `false`
    {ChatWeb.Endpoint,
     server: true,
     code_reloader: false,
     watchers: false,
     live_reload: nil,
     http: false,
     url: [scheme: "https", host: host, port: port],
     https: [
       ip: {127, 0, 0, 1},
       port: port,
       certfile: env!.("TLS_CERT"),
       keyfile: env!.("TLS_KEY")
     ]},
    {Chat.Repo,
     hostname: "localhost",
     port: "PG_PORT" |> env!.() |> String.to_integer(),
     username: "postgres",
     database: env!.("PG_DATABASE"),
     pool_size: 6}
  ]
)
# Persistent: loading an application must not put its defaults back
|> Application.put_all_env(persistent: true)

# Relative to the current directory; AdminDB's path is compiled in as `priv/db/../…`
File.mkdir_p!("priv/db")

# What the tunnel client and `Req` trust from here on
:ok = "TLS_CA" |> env!.() |> :public_key.cacerts_load()

{:ok, _} = Application.ensure_all_started(:chat)

# The dev endpoint recompiles on every request while it finds `Mix.Project`
:code.del_path(:mix)
:code.purge(Mix.Project)
:code.delete(Mix.Project)

defmodule Acceptance.Instance do
  @moduledoc false

  alias Chat.Data.Integrity
  alias Chat.Data.Schemas.UserCard
  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.User
  alias Chat.Data.VouchToken, as: VouchTokenData
  alias Chat.Pq.KeyWitnessBot
  alias Chat.Pq.OwnerBootstrap
  alias Custodian.Descriptor

  def run_node(base, gateways) do
    owner = create_owner()
    draft = base |> get!("/recovery/node/endorsement/draft")
    Enum.each(KeyWitnessBot.shapes(), &vouch(owner, draft, &1))

    urls = [
      base <> "/recovery/node" | Enum.map(gateways, &"https://#{&1}/recovery/via/#{draft["id"]}")
    ]

    await(fn -> endorse(owner, draft, base, urls) end)
    await(fn -> Req.get!(base <> "/recovery/node/health", retry: false).status == 200 end)
    draft["id"]
  end

  defp create_owner do
    identity = User.generate_pq_identity("Acceptance owner")
    card = User.extract_pq_card(identity)

    # The first migrations clear `user_cards`
    await(&migrated?/0)

    {:ok, _} =
      %UserCard{} |> UserCard.create_changeset(Map.from_struct(card)) |> User.upsert_card()

    :ok = KeyWitnessBot.Card.store()
    :registered = OwnerBootstrap.maybe_register_owner(card.user_hash, identity.sign_pkey)
    Map.put(identity, :user_hash, card.user_hash)
  end

  defp migrated? do
    path = Application.app_dir(:chat, "priv/repo/migrations")

    # Creating the table here too could make chat's own migrator fail; until it
    # exists the query raises
    Chat.Repo
    |> Ecto.Migrator.migrations([path], skip_table_creation: true)
    |> Enum.all?(fn {status, _version, _name} -> status == :up end)
  end

  defp vouch(owner, draft, shape) do
    token = %VouchToken{
      kind: "device.#{draft["device_id"]}.storage.write.#{shape}",
      issuer_hash: owner.user_hash,
      subject_hash: draft["key_witness_bot"]["user_hash"],
      owner_timestamp: System.os_time(:second),
      deleted_flag: false
    }

    signature = token |> Integrity.signature_payload() |> EnigmaPq.sign(owner.sign_skey)
    fields = %{token | sign_b64: signature} |> Map.from_struct()

    {:ok, _} =
      %VouchToken{} |> VouchToken.create_changeset(fields) |> VouchTokenData.upsert_vouch_token()
  end

  defp endorse(owner, draft, base, urls) do
    issued_at = System.os_time(:second)

    signature =
      %{
        id: draft["id"],
        urls: urls,
        chain: draft["chain"],
        contract: draft["contract"],
        operator: owner.user_hash,
        issued_at: issued_at
      }
      |> Descriptor.signed_bytes()
      |> EnigmaPq.sign(owner.sign_skey)

    response =
      Req.post!(base <> "/recovery/node/endorsement",
        retry: false,
        json: %{
          operator: owner.user_hash,
          urls: urls,
          issued_at: issued_at,
          operator_sig: Base.encode64(signature)
        }
      )

    response.status == 200 || raise "endorsement refused: #{inspect(response.body)}"
  end

  defp get!(base, path), do: Req.get!(base <> path, retry: :transient).body

  def await(check, tries \\ 120) do
    done? =
      try do
        check.()
      rescue
        error -> if tries == 0, do: reraise(error, __STACKTRACE__), else: false
      end

    cond do
      done? -> :ok
      tries == 0 -> raise "gave up waiting"
      true -> Process.sleep(500) && await(check, tries - 1)
    end
  end
end

base = "https://#{host}:#{port}"

if System.get_env("RUN_NODE") == "true" do
  gateways = "NODE_GATEWAYS" |> System.get_env("") |> String.split()
  IO.puts("READY " <> Acceptance.Instance.run_node(base, gateways))
else
  Acceptance.Instance.await(fn -> Req.get!(base <> "/recovery/api/health").status == 200 end)
  IO.puts("READY")
end

Process.sleep(:infinity)
