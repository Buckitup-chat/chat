defmodule Chat.Recovery.Gateway.RateLimiterTest do
  @moduledoc "Not async: the limiter is one per VM."

  use ExUnit.Case, async: false

  alias Chat.Recovery.Gateway.RateLimiter

  test "parallel requests do not get past the limit" do
    start_supervised!({RateLimiter, max_requests_per_address: 5, max_requests_per_node: 1_000})

    answers =
      1..200
      |> Task.async_stream(
        fn i -> RateLimiter.check_and_increment("n_#{i}", {127, 0, 0, 1}) end,
        max_concurrency: 200
      )
      |> Enum.map(fn {:ok, answer} -> answer end)

    assert 5 == Enum.count(answers, &(&1 == :ok))
  end

  test "a refused request is counted against neither key" do
    start_supervised!({RateLimiter, max_requests_per_address: 1, max_requests_per_node: 2})

    assert :ok == RateLimiter.check_and_increment("n_1", {127, 0, 0, 1})
    assert {:error, :rate_limited, _} = RateLimiter.check_and_increment("n_1", {127, 0, 0, 1})
    assert :ok == RateLimiter.check_and_increment("n_1", {127, 0, 0, 2})
  end
end
