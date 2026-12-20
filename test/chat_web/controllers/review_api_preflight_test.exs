defmodule ChatWeb.ReviewApiPreflightTest do
  use ChatWeb.ConnCase, async: true

  test "answers a browser's CORS preflight on the bot API", %{conn: conn} do
    for path <- ["/r/api/token/bind", "/r/api/bot/start"] do
      res =
        conn
        |> put_req_header("origin", "https://venue.example")
        |> put_req_header("access-control-request-method", "POST")
        |> put_req_header("access-control-request-headers", "content-type")
        |> options(path)

      assert res.status in [200, 204]
      assert get_resp_header(res, "access-control-allow-origin") != []
    end
  end
end
