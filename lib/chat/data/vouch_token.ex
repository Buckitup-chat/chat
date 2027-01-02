defmodule Chat.Data.VouchToken do
  @moduledoc """
  Data access for vouch_tokens, on the Default unit: a vouch or a revoke counts in
  every check as soon as its write returns.
  """

  import Chat.Db, only: [repo: 0]
  import Ecto.Query

  alias Chat.Data.Schemas.VouchToken
  alias Chat.Data.VouchToken.Changes

  @default_max_depth 7

  def default_max_depth, do: @default_max_depth

  def resource_forest do
    %{
      "device" => %{
        :device_id => %{
          "storage" => %{
            "read" => :shape,
            "write" => :shape
          },
          "admin" => %{},
          "recovery" => %{
            "gateway" => %{}
          }
        }
      },
      "origins" => %{
        :origin_hash => %{
          "reviews" => %{
            "write" => :review_token
          }
        }
      }
    }
  end

  def get_vouch_token(kind, issuer_hash, subject_hash) do
    repo().get_by(VouchToken, kind: kind, issuer_hash: issuer_hash, subject_hash: subject_hash)
  end

  def chain_distance(owner_hash, subject_hash, scope_prefix, max_depth \\ @default_max_depth) do
    [root_segment | _] = String.split(scope_prefix, ".")

    params = [owner_hash, scope_prefix, max_depth, subject_hash, root_segment]

    case repo().query!(chain_distance_sql(), params) do
      %{rows: [[distance]]} when is_integer(distance) -> {:ok, distance}
      _ -> :unreachable
    end
  end

  defp chain_distance_sql do
    """
    WITH RECURSIVE trust_chain AS (
      SELECT
        vt.subject_hash                AS user_hash,
        1                              AS distance,
        scope_intersect($2, vt.kind)   AS effective_scope,
        false                          AS widened
      FROM vouch_tokens vt
      WHERE vt.issuer_hash  = $1
        AND (vt.kind = $5 OR vt.kind LIKE $5 || '.%')
        AND scope_intersect($2, vt.kind) IS NOT NULL
        AND vt.deleted_flag = false
        AND NOT EXISTS (
          SELECT 1 FROM vouch_tokens t
          WHERE t.issuer_hash  = vt.issuer_hash
            AND t.subject_hash = vt.subject_hash
            AND t.deleted_flag = true
            AND scope_narrower_or_eq(vt.kind, t.kind)
        )

      UNION ALL

      SELECT
        vt.subject_hash,
        tc.distance + 1,
        scope_intersect(tc.effective_scope, vt.kind),
        tc.widened OR NOT scope_narrower_or_eq(vt.kind, tc.effective_scope)
      FROM vouch_tokens vt
      JOIN trust_chain tc ON vt.issuer_hash = tc.user_hash
      WHERE (vt.kind = $5 OR vt.kind LIKE $5 || '.%')
        AND scope_intersect(tc.effective_scope, vt.kind) IS NOT NULL
        AND vt.deleted_flag = false
        AND tc.distance     < $3
        AND NOT EXISTS (
          SELECT 1 FROM vouch_tokens t
          WHERE t.issuer_hash  = vt.issuer_hash
            AND t.subject_hash = vt.subject_hash
            AND t.deleted_flag = true
            AND scope_narrower_or_eq(vt.kind, t.kind)
        )
    )
    CYCLE user_hash SET is_cycle USING path

    SELECT MIN(distance) AS chain_distance
    FROM trust_chain
    WHERE NOT is_cycle
      AND user_hash = $4
      AND (
        (NOT widened AND (scope_narrower_or_eq(effective_scope, $2)
                          OR scope_narrower_or_eq($2, effective_scope)))
        OR
        (widened AND scope_narrower_or_eq($2, effective_scope))
      )
      AND NOT EXISTS (
        SELECT 1 FROM vouch_tokens t
        WHERE t.issuer_hash  = $1
          AND t.subject_hash = $4
          AND t.deleted_flag = true
          AND scope_narrower_or_eq($2, t.kind)
      )
    """
  end

  def attenuates?(granted, requested) do
    granted_parts = String.split(granted, ".")
    requested_parts = String.split(requested, ".")

    length(requested_parts) >= length(granted_parts) and
      granted_parts
      |> Enum.zip(requested_parts)
      |> Enum.all?(fn
        {"*", _} -> true
        {g, r} -> g == r
      end)
  end

  @doc "Kinds of live vouches `subject_hash` holds of `scope_prefix` itself or under it."
  def my_vouch_prefixes(subject_hash, scope_prefix) do
    from(vt in VouchToken,
      where:
        vt.subject_hash == ^subject_hash and vt.deleted_flag == false and
          (vt.kind == ^scope_prefix or like(vt.kind, ^(like_escape(scope_prefix) <> ".%"))),
      select: vt.kind
    )
    |> repo().all()
  end

  @doc "Which of `kinds` `issuer_hash` holds live vouches of for `subject_hash`."
  def exact_vouches(issuer_hash, subject_hash, kinds) do
    from(vt in VouchToken,
      where:
        vt.issuer_hash == ^issuer_hash and vt.subject_hash == ^subject_hash and
          vt.kind in ^kinds and vt.deleted_flag == false,
      select: vt.kind
    )
    |> repo().all()
  end

  @doc "Kinds of live vouches for `subject_hash` under `scope_prefix`."
  def scoped_vouch_kinds(subject_hash, scope_prefix) do
    subject_hash
    |> live_scoped_query(scope_prefix)
    |> select([vt], vt.kind)
    |> repo().all()
  end

  defp live_scoped_query(subject_hash, scope_prefix) do
    from(vt in VouchToken,
      where:
        vt.subject_hash == ^subject_hash and
          like(vt.kind, ^(like_escape(scope_prefix) <> ".%")) and
          vt.deleted_flag == false
    )
  end

  defp like_escape(text), do: String.replace(text, ["\\", "%", "_"], &("\\" <> &1))

  def upsert_vouch_token(changeset) do
    changeset
    |> repo().insert(
      on_conflict: vouch_token_upsert_query(),
      conflict_target: [:kind, :issuer_hash, :subject_hash],
      allow_stale: true
    )
    |> tap(&announce/1)
  end

  defp announce({:ok, vouch}), do: Changes.announce(vouch.subject_hash)
  defp announce(_error), do: :ok

  @doc """
  How `Chat.Storage.Pg.BatchSync` copies vouch tokens between units: a newer row
  replaces the older one, or a drive with an old grant would bring back a vouch
  revoked while it was away.
  """
  def batch_sync_config do
    %{
      diff_fields: [:kind, :issuer_hash, :subject_hash, :owner_timestamp, :deleted_flag],
      on_conflict: vouch_token_upsert_query()
    }
  end

  # Only a newer row replaces the stored one: a peer snapshot replays old rows
  # as inserts, and an older grant must not undo a newer tombstone. On an equal
  # timestamp the tombstone wins (see Validation.validate_supersedes).
  defp vouch_token_upsert_query do
    from(v in VouchToken,
      update: [
        set: [
          deleted_flag: fragment("EXCLUDED.deleted_flag"),
          owner_timestamp: fragment("EXCLUDED.owner_timestamp"),
          sign_b64: fragment("EXCLUDED.sign_b64")
        ]
      ],
      where:
        is_nil(v.owner_timestamp) or
          v.owner_timestamp < fragment("EXCLUDED.owner_timestamp") or
          (v.owner_timestamp == fragment("EXCLUDED.owner_timestamp") and
             fragment("EXCLUDED.deleted_flag") and not v.deleted_flag)
    )
  end
end
