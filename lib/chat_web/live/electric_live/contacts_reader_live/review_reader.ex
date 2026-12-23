defmodule ChatWeb.ElectricLive.ContactsReaderLive.ReviewReader do
  @moduledoc """
  Reads a user's review_list and contact_review_list, decrypts review passwords, fetches and
  decrypts reviews.

  Uses trimmed columns on the review_list shape to drop the ~4.6 KB `sign_b64` per row.
  Entries with `deleted_flag` set are retracted and excluded.
  """

  alias ChatWeb.ElectricLive.DialogSandboxLive.Crypto
  alias ChatWeb.ElectricLive.ReviewContent
  alias ChatWeb.ElectricLive.SandboxHttp

  @doc """
  Reads a user's reviews via their review_list. Returns decrypted reviews grouped
  with their public visibility status.

  `auth` is `%{user_hash: _, sign_skey: _}` for the *reader* (not necessarily the
  target `user_hash`).
  """
  def read(user_hash, list_password, base_url, auth) do
    entries = fetch_list("review_list", user_hash, base_url, auth)
    contact_entries = fetch_list("contact_review_list", user_hash, base_url, auth)
    pub_passwords = fetch_active_rows(entries, base_url, "review_public_passwords", auth)

    reviews = read_reviews(entries, "review", list_password, base_url, auth)

    contact_reviews =
      contact_entries
      |> read_reviews("contact_review", list_password, base_url, auth)
      |> Enum.map(&Map.put(&1, :contacts_only, true))

    {:ok,
     %{
       entries: entries ++ contact_entries,
       reviews: Enum.sort_by(reviews ++ contact_reviews, &parse_int(&1.owner_timestamp), :desc),
       public_passwords: build_public_password_map(pub_passwords),
       log_entries: []
     }}
  end

  @doc "Decrypts a review's content with the given key. Returns a map or nil."
  def decrypt_review_content(review, review_password) do
    case ReviewContent.decode(review["content_b64"], review_password) do
      {:ok, %{rating: rating, text: text}} ->
        %{
          review_hash: review["review_hash"],
          origin_hash: review["origin_hash"],
          author_hash: review["author_hash"],
          contacts_only: false,
          rating: rating,
          text: text,
          owner_timestamp: review["owner_timestamp"]
        }

      :error ->
        nil
    end
  end

  @doc "Groups public passwords by review_hash, returning `%{hash => has_password?}`."
  def build_public_password_map(passwords) do
    passwords
    |> Enum.group_by(& &1["review_hash"])
    |> Map.new(fn {hash, entries} ->
      latest = Enum.max_by(entries, &parse_int(&1["owner_timestamp"]))
      {hash, latest["password_b64"] != nil}
    end)
  end

  defp read_reviews(entries, table, list_password, base_url, auth) do
    passwords = decrypt_list_entries(entries, list_password)

    entries
    |> fetch_active_rows(base_url, table, auth)
    |> decrypt_reviews(passwords)
  end

  defp fetch_list(table, user_hash, base_url, auth) do
    case SandboxHttp.fetch_shape_gated(base_url, table, "user_hash='#{user_hash}'", auth) do
      {:ok, rows, _logs} -> Enum.reject(rows, &deleted?/1)
      {:error, _reason, _logs} -> []
    end
  end

  defp decrypt_list_entries(entries, list_password) do
    entries
    |> Enum.flat_map(fn entry ->
      case decrypt_password(entry["password_b64"], list_password) do
        {:ok, password} -> [{entry["review_hash"], password}]
        :error -> []
      end
    end)
    |> Map.new()
  end

  defp decrypt_password(nil, _), do: :error
  defp decrypt_password("", _), do: :error

  defp decrypt_password(password_b64, list_password) do
    password_b64
    |> Crypto.decode_binary_field()
    |> EnigmaPq.aes_gcm_decrypt(list_password)
    |> case do
      result when is_binary(result) -> {:ok, result}
      _ -> :error
    end
  end

  # Rows of `table` for every origin the list entries name
  defp fetch_active_rows(entries, base_url, table, auth) do
    entries
    |> Enum.map(& &1["origin_hash"])
    |> Enum.uniq()
    |> Enum.flat_map(fn origin_hash ->
      case SandboxHttp.fetch_shape_gated(
             base_url,
             table,
             "origin_hash = '#{origin_hash}'",
             auth
           ) do
        {:ok, rows, _logs} -> Enum.reject(rows, &deleted?/1)
        {:error, _reason, _logs} -> []
      end
    end)
  end

  defp decrypt_reviews(reviews, passwords) do
    Enum.flat_map(reviews, fn review ->
      case Map.get(passwords, review["review_hash"]) do
        nil -> []
        password -> List.wrap(decrypt_review_content(review, password))
      end
    end)
  end

  defp deleted?(row), do: row["deleted_flag"] in [true, "true", "t"]

  defp parse_int(v) when is_integer(v), do: v
  defp parse_int(v) when is_binary(v), do: String.to_integer(v)
end
