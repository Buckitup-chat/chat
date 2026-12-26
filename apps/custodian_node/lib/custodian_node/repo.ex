defmodule CustodianNode.Repo do
  @moduledoc """
  The node's connection, under its own Postgres role (`CustodianNode.Isolation`),
  to the database where chat's migrations made its tables.
  """

  use Ecto.Repo, otp_app: :custodian_node, adapter: Ecto.Adapters.Postgres
end
