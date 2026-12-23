defmodule Chat.Data.Types.ContactReviewListSignHash do
  @moduledoc "Signature hash for contact_review_list entries. Custom Ecto type."

  alias Chat.Data.Types.Consts

  use Chat.Data.Types.PrefixedHash, prefix: Consts.contact_review_list_sign_prefix()
end
