defmodule Chat.Recovery.Eth.Keccak do
  @moduledoc """
  Keccak-256 as Ethereum uses it, in pure Elixir.

  Not `:sha3_256`: FIPS 202 SHA3 pads with `0x06`, the original Keccak that
  Ethereum adopted pads with `0x01`, so the digests differ. Pure Elixir keeps
  the firmware free of another native dependency to cross-compile.
  """

  import Bitwise

  @rate 136
  @mask 0xFFFFFFFFFFFFFFFF

  @round_constants [
    0x0000000000000001,
    0x0000000000008082,
    0x800000000000808A,
    0x8000000080008000,
    0x000000000000808B,
    0x0000000080000001,
    0x8000000080008081,
    0x8000000000008009,
    0x000000000000008A,
    0x0000000000000088,
    0x0000000080008009,
    0x000000008000000A,
    0x000000008000808B,
    0x800000000000008B,
    0x8000000000008089,
    0x8000000000008003,
    0x8000000000008002,
    0x8000000000000080,
    0x000000000000800A,
    0x800000008000000A,
    0x8000000080008081,
    0x8000000000008080,
    0x0000000080000001,
    0x8000000080008008
  ]

  # Rho rotation of lane `x + 5y`, in lane order.
  @rotations [0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 39] ++
               [41, 45, 15, 21, 8, 18, 2, 61, 56, 14]

  # Lane `x + 5y`: its rotation, and the lane the pi step moves it to.
  @rho_pi for y <- 0..4,
              x <- 0..4,
              do: {x + 5 * y, Enum.at(@rotations, x + 5 * y), y + 5 * rem(2 * x + 3 * y, 5)}

  @doc "Keccak-256 digest (32 bytes) of `data`."
  @spec hash(binary()) :: <<_::256>>
  def hash(data) when is_binary(data) do
    data
    |> pad()
    |> absorb(Tuple.duplicate(0, 25))
    |> squeeze()
  end

  defp pad(data) do
    case @rate - rem(byte_size(data), @rate) do
      1 -> data <> <<0x81>>
      n -> data <> <<0x01, 0::size((n - 2) * 8), 0x80>>
    end
  end

  defp absorb(<<>>, state), do: state

  defp absorb(<<block::binary-size(@rate), rest::binary>>, state) do
    lanes = for <<lane::little-64 <- block>>, do: lane

    lanes
    |> Enum.with_index()
    |> Enum.reduce(state, fn {lane, i}, acc -> put_elem(acc, i, bxor(elem(acc, i), lane)) end)
    |> permute()
    |> then(&absorb(rest, &1))
  end

  defp squeeze(state), do: for(i <- 0..3, into: <<>>, do: <<elem(state, i)::little-64>>)

  defp permute(state), do: Enum.reduce(@round_constants, state, &round/2)

  defp round(rc, a) do
    [first | rest] = a |> theta() |> rho_pi() |> chi()

    List.to_tuple([bxor(first, rc) | rest])
  end

  defp theta(a) do
    c = for x <- 0..4, do: Enum.reduce(0..4, 0, &bxor(&2, elem(a, x + 5 * &1)))
    c = List.to_tuple(c)
    d = for x <- 0..4, do: bxor(elem(c, rem(x + 4, 5)), rotl(elem(c, rem(x + 1, 5)), 1))
    d = List.to_tuple(d)

    for(i <- 0..24, do: bxor(elem(a, i), elem(d, rem(i, 5))))
    |> List.to_tuple()
  end

  defp rho_pi(a) do
    Enum.reduce(@rho_pi, a, fn {from, rotation, to}, b ->
      put_elem(b, to, rotl(elem(a, from), rotation))
    end)
  end

  defp chi(b), do: for(y <- 0..4, x <- 0..4, do: chi_lane(b, x, y))

  defp chi_lane(b, x, y) do
    lane = fn dx -> elem(b, rem(x + dx, 5) + 5 * y) end
    bxor(lane.(0), band(bxor(lane.(1), @mask), lane.(2)))
  end

  defp rotl(v, 0), do: v
  defp rotl(v, n), do: band(bor(v <<< n, v >>> (64 - n)), @mask)
end
