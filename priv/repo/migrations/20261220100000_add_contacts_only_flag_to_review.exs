defmodule Chat.Repo.Migrations.AddContactsOnlyFlagToReview do
  @moduledoc """
  Adds the `to_contacts` tier marker (docs/pq/reqs/reviews/pq_review_contacts_only.in_progress.md).

  Set at insert and never changed; archived versions carry it too, since it is
  part of what the author signed.
  """

  use Ecto.Migration

  def change do
    alter table(:review) do
      add(:contacts_only_flag, :boolean, null: false, default: false)
    end

    alter table(:review_versions) do
      add(:contacts_only_flag, :boolean, null: false, default: false)
    end
  end
end
