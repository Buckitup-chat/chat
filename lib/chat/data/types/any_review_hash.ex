defmodule Chat.Data.Types.AnyReviewHash do
  @moduledoc """
  Identifier of either review kind: `rv_…` (`review`) or `crv_…` (`contact_review`). Custom Ecto type.

  For rows that serve both, such as a write token, which is spent on one review of any kind.
  """

  use Ecto.Type

  alias Chat.Data.Types.ContactReviewHash
  alias Chat.Data.Types.ReviewHash

  @impl true
  def type, do: :string

  @impl true
  def cast(value), do: first_ok(& &1.cast(value))

  @impl true
  def dump(value), do: first_ok(& &1.dump(value))

  @impl true
  def load(value), do: first_ok(& &1.load(value))

  defp first_ok(fun) do
    with :error <- fun.(ReviewHash), do: fun.(ContactReviewHash)
  end
end
