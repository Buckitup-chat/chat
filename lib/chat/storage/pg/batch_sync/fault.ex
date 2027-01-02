defmodule Chat.Storage.Pg.BatchSync.Fault do
  @moduledoc """
  Tells how far an error of a repo call reaches, for
  `Chat.Storage.Pg.BatchSync.TableSync`.
  """

  @row_codes [
    :foreign_key_violation,
    :check_violation,
    :unique_violation,
    :not_null_violation
  ]

  # `:query_canceled` is also how a client timeout comes back
  @transient_codes [
    :query_canceled,
    :deadlock_detected,
    :lock_not_available,
    :serialization_failure,
    :admin_shutdown,
    :crash_shutdown,
    :cannot_connect_now
  ]

  @type t :: {:row | :batch | :transient | :fatal, Exception.t()}

  @doc """
  Tags the error with what it means for the copy:

  - `:row` — a constraint rejected one row, the others of its batch can be copied
  - `:batch` — Postgres rejected the query for another reason (a full disk, bad data)
  - `:transient` — the same query may work a moment later
  - `:fatal` — the copy cannot go on
  """
  @spec classify(Exception.t()) :: t()
  def classify(error) do
    case error do
      %Postgrex.Error{postgres: %{code: code}} when code in @row_codes ->
        {:row, error}

      %Postgrex.Error{postgres: %{code: code}} when code in @transient_codes ->
        {:transient, error}

      %Postgrex.Error{postgres: %{}} ->
        {:batch, error}

      %DBConnection.ConnectionError{} ->
        {:transient, error}

      _ ->
        {:fatal, error}
    end
  end
end
