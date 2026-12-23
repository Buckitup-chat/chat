defmodule Chat.Data.Types.ContactReviewSignHash do
  @moduledoc "Signature hash for contact review versions. Custom Ecto type."

  alias Chat.Data.Types.Consts

  use Chat.Data.Types.PrefixedHash, prefix: Consts.contact_review_sign_prefix()
end
