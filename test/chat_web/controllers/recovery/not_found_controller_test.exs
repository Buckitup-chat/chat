defmodule ChatWeb.Recovery.NotFoundControllerTest do
  use ChatWeb.ConnCase, async: true

  @paths ~W(/recovery /recovery/api/anything-unknown /recovery/node/unknown /recovery/via/0xabc/info)

  test "unknown recovery paths answer JSON 404 to any origin, not the SPA", %{conn: conn} do
    for path <- @paths do
      response = conn |> put_req_header("origin", "https://elsewhere.example") |> get(path)

      assert json_response(response, 404) == %{"error" => "not_found"}
      assert get_resp_header(response, "access-control-allow-origin") == ["*"]
    end
  end

  test "an unknown POST with a JSON body answers JSON 404", %{conn: conn} do
    response =
      conn
      |> put_req_header("content-type", "application/json")
      |> post("/recovery/node/unknown", ~S({"a": 1}))

    assert json_response(response, 404) == %{"error" => "not_found"}
  end

  test "a cross-origin POST with malformed JSON answers JSON 400 with CORS", %{conn: conn} do
    response =
      conn
      |> put_req_header("origin", "https://elsewhere.example")
      |> put_req_header("content-type", "application/json")
      |> post("/recovery/node/unknown", ~S({"a": ))

    assert json_response(response, 400) == %{"error" => "malformed_body"}
    assert get_resp_header(response, "access-control-allow-origin") == ["*"]
  end

  test "a cross-origin POST with a body over 64 KiB answers JSON 413 with CORS", %{conn: conn} do
    response =
      conn
      |> put_req_header("origin", "https://elsewhere.example")
      |> put_req_header("content-type", "application/json")
      |> post("/recovery/node/shares", Jason.encode!(%{nonce: String.duplicate("n", 64 * 1024)}))

    assert json_response(response, 413) == %{"error" => "too_large"}
    assert get_resp_header(response, "access-control-allow-origin") == ["*"]
  end

  test "an HTML-accepting client still gets the JSON 404", %{conn: conn} do
    response =
      conn
      |> put_req_header("accept", "text/html")
      |> get("/recovery/api/anything-unknown")

    assert json_response(response, 404) == %{"error" => "not_found"}
  end

  test "a preflight on any recovery path allows any origin", %{conn: conn} do
    for path <- @paths do
      response =
        conn
        |> put_req_header("origin", "https://elsewhere.example")
        |> put_req_header("access-control-request-method", "POST")
        |> options(path)

      assert response.status == 204
      assert get_resp_header(response, "access-control-allow-origin") == ["*"]
      assert [methods] = get_resp_header(response, "access-control-allow-methods")
      assert methods =~ "POST"
    end
  end

  test "OPTIONS without preflight headers is not an error", %{conn: conn} do
    assert conn |> options("/recovery/api/anything-unknown") |> response(204) == ""
  end
end
