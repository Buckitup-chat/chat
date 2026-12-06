defmodule Chat.Firmware.Crypt do
  @moduledoc """
  Streaming encryption of firmware files (`.fw.enc`), chunked AES-256-GCM.

  Pure: keys are passed in. Format is described in `Chat.Firmware.Crypt.Format`.
  Each chunk is one `EnigmaPq` AES-GCM blob whose AAD binds the header, the chunk
  index and the "last" flag — so reordering, truncation, header tampering and
  trailing data are all detected.
  """

  alias Chat.Firmware.Crypt.Format
  alias Chat.Firmware.Keys

  @default_chunk_size 1024 * 1024

  @type decrypt_error ::
          :bad_magic
          | :unsupported_version
          | {:unknown_key, String.t()}
          | :corrupt
          | :truncated
          | {:write_failed, File.posix()}

  @spec encrypt_file(Path.t(), Path.t(), binary(), keyword()) :: {:ok, Path.t()}
  def encrypt_file(src, dst, key, opts \\ []) do
    chunk_size = Keyword.get(opts, :chunk_size, @default_chunk_size)
    header = key |> Keys.key_id() |> Format.header(chunk_size)

    File.open!(dst, [:write, :binary], fn out ->
      IO.binwrite(out, header)

      src
      |> File.stream!(chunk_size)
      |> with_last_flag()
      |> Stream.with_index()
      |> Enum.each(fn {{plain, last?}, index} ->
        plain
        |> EnigmaPq.aes_gcm_encrypt(key, Format.aad(header, index, last?))
        |> Format.frame()
        |> then(&IO.binwrite(out, &1))
      end)
    end)

    {:ok, dst}
  end

  defp with_last_flag(chunks) do
    Stream.transform(
      chunks,
      fn -> nil end,
      fn chunk, prev -> {if(prev, do: [{prev, false}], else: []), chunk} end,
      fn prev -> {[{prev || "", true}], nil} end,
      fn _ -> :ok end
    )
  end

  @spec decrypt_file(Path.t(), Path.t(), [binary()]) :: {:ok, Path.t()} | {:error, decrypt_error}
  def decrypt_file(src, dst, keys) do
    src
    |> File.open!([:read, :binary, :raw, :read_ahead], fn input ->
      File.open!(dst, [:write, :binary], &decrypt_stream(input, &1, keys))
    end)
    |> case do
      :ok ->
        {:ok, dst}

      {:error, _} = error ->
        File.rm(dst)
        error
    end
  end

  defp decrypt_stream(input, out, keys) do
    with {:ok, header} <- read_header(input),
         {:ok, %{key_id: key_id, chunk_size: chunk_size}} <- Format.parse_header(header),
         {:ok, key} <- find_key(keys, key_id) do
      ctx = %{
        in: input,
        out: out,
        key: key,
        header: header,
        max_blob: chunk_size + Format.blob_overhead()
      }

      decrypt_chunks(ctx, 0)
    end
  end

  defp find_key(keys, key_id) do
    case Enum.find(keys, &(Keys.key_id(&1) == key_id)) do
      nil -> {:error, {:unknown_key, key_id}}
      key -> {:ok, key}
    end
  end

  defp decrypt_chunks(ctx, index) do
    with {:ok, <<length::32>>} <- read_exact(ctx.in, 4, :truncated),
         {:length_in_bounds, true} <-
           {:length_in_bounds, length in Format.blob_overhead()..ctx.max_blob},
         {:ok, blob} <- read_exact(ctx.in, length, :truncated),
         {:ok, plain, last?} <- open_blob(ctx, blob, index),
         :ok <- write_plain(ctx.out, plain) do
      if last?, do: expect_eof(ctx.in), else: decrypt_chunks(ctx, index + 1)
    else
      {:length_in_bounds, false} -> {:error, :corrupt}
      error -> error
    end
  end

  defp open_blob(ctx, blob, index) do
    [false, true]
    |> Enum.find_value({:error, :corrupt}, fn last? ->
      case EnigmaPq.aes_gcm_decrypt(blob, ctx.key, Format.aad(ctx.header, index, last?)) do
        plain when is_binary(plain) -> {:ok, plain, last?}
        :error -> nil
      end
    end)
  end

  defp write_plain(out, plain) do
    case :file.write(out, plain) do
      :ok -> :ok
      {:error, reason} -> {:error, {:write_failed, reason}}
    end
  end

  defp expect_eof(input) do
    case :file.read(input, 1) do
      :eof -> :ok
      {:ok, _} -> {:error, :corrupt}
    end
  end

  defp read_header(input) do
    case :file.read(input, Format.header_size()) do
      {:ok, header} -> {:ok, header}
      :eof -> {:error, :bad_magic}
    end
  end

  defp read_exact(input, size, short_error) do
    case :file.read(input, size) do
      {:ok, data} when byte_size(data) == size -> {:ok, data}
      _ -> {:error, short_error}
    end
  end

  @spec encrypted?(Path.t()) :: boolean()
  def encrypted?(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 4)) do
      {:ok, magic} -> magic == Format.magic()
      {:error, _} -> false
    end
  end

  defdelegate parse_asset_name(name), to: Format
end
