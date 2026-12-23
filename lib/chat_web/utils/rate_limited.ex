defmodule ChatWeb.Utils.RateLimited do
  @moduledoc "`RateLimiter` checks as `with` steps, and the 429 response for them."

  import Phoenix.Controller, only: [json: 2]
  import Plug.Conn, only: [put_resp_header: 3, put_status: 2]

  alias ChatWeb.RateLimiter

  def check(key) do
    case RateLimiter.check(key) do
      :ok -> :ok
      {:error, retry_after} -> {:error, {:rate_limited, retry_after}}
    end
  end

  def too_many_requests(conn, retry_after) do
    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after))
    |> put_status(:too_many_requests)
    |> json(%{error: "Too many requests", retry_after: retry_after})
  end
end
