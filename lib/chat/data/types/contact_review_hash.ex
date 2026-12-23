defmodule Chat.Data.Types.ContactReviewHash do
  @moduledoc "Unique contact review identifier. Custom Ecto type."

  alias Chat.Data.Types.Consts

  use Chat.Data.Types.PrefixedHash, prefix: Consts.contact_review_prefix()
end
