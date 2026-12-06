defmodule Chat.Firmware.CryptTest do
  use ExUnit.Case, async: true

  alias Chat.Firmware.Crypt
  alias Chat.Firmware.Keys

  @chunk 32
  @key :crypto.strong_rand_bytes(32)
  @other_key :crypto.strong_rand_bytes(32)
  @fixture "test/fixtures/firmware/platform.0.0.1.630dcd.fw.enc"
  @fixture_plain "test/fixtures/firmware/sample.fw"

  @moduletag :tmp_dir

  describe "round-trip" do
    test "sizes 0, 1, chunk-1, chunk, chunk+1 and multi-chunk", %{tmp_dir: dir} do
      for size <- [0, 1, @chunk - 1, @chunk, @chunk + 1, 3 * @chunk + 5] do
        plain = :crypto.strong_rand_bytes(size)
        enc = encrypt(dir, plain)

        assert Crypt.encrypted?(enc)
        assert {:ok, out} = Crypt.decrypt_file(enc, Path.join(dir, "out"), [@other_key, @key])
        assert File.read!(out) == plain, "size #{size}"
      end
    end

    test "default chunk size handles more than one MiB", %{tmp_dir: dir} do
      plain = :crypto.strong_rand_bytes(1024 * 1024 + 3)
      src = write(dir, "big.fw", plain)
      enc = Path.join(dir, "big.fw.enc")

      assert {:ok, ^enc} = Crypt.encrypt_file(src, enc, @key)
      assert {:ok, out} = Crypt.decrypt_file(enc, Path.join(dir, "big.out"), [@key])
      assert File.read!(out) == plain
    end
  end

  describe "decrypt errors" do
    setup %{tmp_dir: dir} do
      enc = encrypt(dir, :crypto.strong_rand_bytes(3 * @chunk))
      %{bytes: File.read!(enc), out: Path.join(dir, "out")}
    end

    test "header problems", %{tmp_dir: dir, bytes: bytes, out: out} do
      <<_magic::binary-4, _version::8, key_id::binary-3, rest::binary>> = bytes
      <<_::binary-4, head::binary-4, chunk_size::32, tail::binary>> = bytes

      for {tampered, error} <- [
            {"XXXX" <> binary_part(bytes, 4, byte_size(bytes) - 4), :bad_magic},
            {"", :bad_magic},
            {<<"BKFW", 2, key_id::binary, rest::binary>>, :unsupported_version},
            {binary_part(bytes, 0, 10), :truncated},
            {<<"BKFW", 1, 0xAB, 0xCD, 0xEF, rest::binary>>, {:unknown_key, "abcdef"}},
            {<<"BKFW", head::binary, chunk_size + 1::32, tail::binary>>, :corrupt}
          ] do
        assert {:error, ^error} = decrypt(dir, tampered, out)
        refute File.exists?(out)
      end
    end

    test "tampered chunk", %{tmp_dir: dir, bytes: bytes, out: out} do
      flip_at = 16 + 4 + 12 + 3
      <<before::binary-size(^flip_at), byte, after_::binary>> = bytes

      assert {:error, :corrupt} =
               decrypt(dir, <<before::binary, Bitwise.bxor(byte, 1), after_::binary>>, out)

      refute File.exists?(out)
    end

    test "swapped chunks", %{tmp_dir: dir, bytes: bytes, out: out} do
      [header, first, second | rest] = split_chunks(bytes)

      assert {:error, :corrupt} =
               decrypt(dir, IO.iodata_to_binary([header, second, first | rest]), out)

      refute File.exists?(out)
    end

    test "truncated: missing last chunk or cut mid-chunk", %{tmp_dir: dir, bytes: bytes, out: out} do
      chunks = split_chunks(bytes)

      for cut <- [Enum.drop(chunks, -1), [bytes |> binary_part(0, byte_size(bytes) - 5)]] do
        assert {:error, :truncated} = decrypt(dir, IO.iodata_to_binary(cut), out)
        refute File.exists?(out)
      end
    end

    test "trailing garbage after the last chunk", %{tmp_dir: dir, bytes: bytes, out: out} do
      assert {:error, :corrupt} = decrypt(dir, bytes <> "x", out)
      refute File.exists?(out)
    end

    test "write failure (disk full, /dev/full) is reported", %{tmp_dir: dir, bytes: bytes} do
      assert {:error, {:write_failed, :enospc}} = decrypt(dir, bytes, "/dev/full")
    end

    defp split_chunks(<<header::binary-16, chunks::binary>>), do: [header | split_frames(chunks)]

    defp split_frames(<<>>), do: []

    defp split_frames(<<len::32, blob::binary-size(len), rest::binary>>),
      do: [<<len::32, blob::binary>> | split_frames(rest)]
  end

  test "encrypted?/1 checks magic only", %{tmp_dir: dir} do
    assert Crypt.encrypted?(@fixture)
    refute Crypt.encrypted?(@fixture_plain)
    refute Crypt.encrypted?(write(dir, "empty", ""))
    refute Crypt.encrypted?(Path.join(dir, "missing"))
  end

  test "parse_asset_name/1" do
    assert {:ok, %{version: "0.9.42", key_id: "3fa9c1"}} =
             Crypt.parse_asset_name("platform.0.9.42.3fa9c1.fw.enc")

    for name <- [
          "platform.0.9.42.fw",
          "platform.0.9.42.fw.enc",
          "platform.0.9.42.3FA9C1.fw.enc",
          "platform.3fa9c1.fw.enc",
          "other.0.9.42.3fa9c1.fw.enc",
          "platform.0.9.42.3fa9c1.fw.enc.bak"
        ] do
      assert :error == Crypt.parse_asset_name(name), name
    end
  end

  test "committed fixture decrypts with the configured test key", %{tmp_dir: dir} do
    assert {:ok, %{key_id: key_id}} = Crypt.parse_asset_name(Path.basename(@fixture))
    assert Keys.known?(key_id)

    assert {:ok, out} = Crypt.decrypt_file(@fixture, Path.join(dir, "fixture.fw"), Keys.all())
    assert File.read!(out) == File.read!(@fixture_plain)
  end

  defp encrypt(dir, plain) do
    src = write(dir, "src.fw", plain)
    enc = Path.join(dir, "src.fw.enc")
    {:ok, ^enc} = Crypt.encrypt_file(src, enc, @key, chunk_size: @chunk)
    enc
  end

  defp decrypt(dir, bytes, out),
    do: dir |> write("bad.fw.enc", bytes) |> Crypt.decrypt_file(out, [@key])

  defp write(dir, name, bytes), do: dir |> Path.join(name) |> tap(&File.write!(&1, bytes))
end
