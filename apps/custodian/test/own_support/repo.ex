defmodule Custodian.Test.Repo do
  @moduledoc false
  use Ecto.Repo, otp_app: :custodian, adapter: Ecto.Adapters.Postgres
end
