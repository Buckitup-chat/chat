defmodule ChatWeb.ElectricLive.ReviewContentTest do
  use ExUnit.Case, async: true

  alias ChatWeb.ElectricLive.ReviewContent

  test "decodes rating and text" do
    password = :crypto.strong_rand_bytes(32)

    assert {:ok, %{rating: 4, text: "Fine"}} =
             ReviewContent.decode(encrypted([4, "", "Fine"], password), password)
  end

  # 07 content polymorphism: a decoder ignores elements it does not know
  test "elements after the third are ignored" do
    password = :crypto.strong_rand_bytes(32)
    content = [5, "", "Good", %{"place" => ["", "p_1", "Cafe", "Main St 1"]}]

    assert {:ok, %{rating: 5, text: "Good"}} =
             ReviewContent.decode(encrypted(content, password), password)
  end

  # Helpers

  defp encrypted(content, password) do
    content
    |> Jason.encode!()
    |> EnigmaPq.aes_gcm_encrypt(password)
    |> Base.encode64()
  end
end
