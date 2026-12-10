defmodule Chat.Recovery.ReadApi.SecretTest do
  use ExUnit.Case, async: true

  alias Chat.Recovery.Indexer.IndexedEvent
  alias Chat.Recovery.ReadApi.Secret

  @owner "0x" <> String.duplicate("a1", 20)
  @recipient "0x" <> String.duplicate("c3", 20)
  @opens 1_800_000_000
  @closes @opens + 3600

  test "events before the secret was added leave nothing" do
    assert nil == Secret.project([])
    assert nil == Secret.project([event("RecoveryInitiated", %{round: 1})])
  end

  test "the window is half open: time lock before it, expired from its end" do
    secret = elected()

    assert [:time_lock, :window, :window, :expired] ==
             for(
               now <- [@opens - 1, @opens, @closes - 1, @closes],
               do: Secret.round_state(secret, now)
             )
  end

  test "the recipient may decrypt in the window only, the owner always, nobody else ever" do
    secret = elected()

    for {now, allowed?} <- [{@opens - 1, false}, {@opens, true}, {@closes, false}] do
      assert allowed? == Secret.can_decrypt?(secret, @recipient, now)
      assert Secret.can_decrypt?(secret, @owner, now)
      refute Secret.can_decrypt?(secret, "0x" <> String.duplicate("0", 40), now)
    end
  end

  test "a vote in progress elects nobody, the zero address included" do
    secret = project([added(), event("RecoveryInitiated", %{round: 1})])

    assert :voting == Secret.round_state(secret, @opens)
    refute Secret.can_decrypt?(secret, secret.recipient, @opens)
  end

  test "a revoked secret is closed to its owner too, even if its round was not" do
    secret = project(election() ++ [event("SecretRevoked", %{})])

    assert :none == Secret.round_state(secret, @opens)
    refute Secret.can_decrypt?(secret, @owner, @opens)
    refute Secret.can_decrypt?(secret, @recipient, @opens)
  end

  test "a new round forgets who the last one elected, and the counter goes on" do
    expired = event("RecoveryExpired", %{round: 1})
    assert %{round: 1, active: false} = project(election() ++ [expired])

    secret = project(election() ++ [expired, event("RecoveryInitiated", %{round: 2})])

    assert %{round: 2} = secret
    assert :voting == Secret.round_state(secret, @opens)
  end

  # Helpers

  defp elected, do: project(election())
  defp project(events), do: Secret.project(events)

  defp election do
    [
      added(),
      event("RecoveryInitiated", %{round: 1}),
      event("RecoveryQuorumReached", %{
        recipient: @recipient,
        execute_after: @opens,
        expires_at: @closes
      })
    ]
  end

  defp added do
    event("SecretAdded", %{
      owner: @owner,
      label: "keys",
      threshold: 2,
      recovery_delay: 600,
      recovery_window: 3600,
      version: 1
    })
  end

  defp event(name, args) do
    args = Map.new(args, fn {key, value} -> {to_string(key), value} end)
    %IndexedEvent{name: name, args: Map.put(args, "id", "0x01")}
  end
end
