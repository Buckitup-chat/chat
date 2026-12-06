defmodule Chat.Firmware.Crypt.Format do
  @moduledoc """
  `.fw.enc` header, chunk AAD and asset file name.

      header (16 bytes): "BKFW" · version 0x01 · key_id 3B · chunk_size u32 BE · 4B zero
      chunk:             blob_length u32 BE · blob (nonce12 · ciphertext · tag16)
      chunk AAD:         header · index::64 · last::8
  """

  @magic "BKFW"
  @version 1
  @header_size 16
  @blob_overhead 12 + 16

  def magic, do: @magic
  def header_size, do: @header_size
  def blob_overhead, do: @blob_overhead

  @spec header(String.t(), pos_integer()) :: binary()
  def header(key_id, chunk_size) do
    <<@magic, @version, Base.decode16!(key_id, case: :lower)::binary-3, chunk_size::32, 0::32>>
  end

  @spec parse_header(binary()) ::
          {:ok, %{key_id: String.t(), chunk_size: pos_integer()}}
          | {:error, :bad_magic | :unsupported_version | :truncated | :corrupt}
  def parse_header(header) do
    case header do
      <<@magic, @version, key_id::binary-3, chunk_size::32, _reserved::binary-4>>
      when chunk_size > 0 ->
        {:ok, %{key_id: Base.encode16(key_id, case: :lower), chunk_size: chunk_size}}

      <<@magic, @version, _::binary-3, 0::32, _::binary-4>> ->
        {:error, :corrupt}

      <<@magic, @version, _::binary>> ->
        {:error, :truncated}

      <<@magic, _version, _::binary>> ->
        {:error, :unsupported_version}

      <<@magic>> <> _ ->
        {:error, :truncated}

      _ ->
        {:error, :bad_magic}
    end
  end

  @spec aad(binary(), non_neg_integer(), boolean()) :: binary()
  def aad(header, index, last?), do: <<header::binary, index::64, if(last?, do: 1, else: 0)::8>>

  @spec frame(binary()) :: iodata()
  def frame(blob), do: [<<byte_size(blob)::32>>, blob]

  @spec asset_name(String.t(), String.t()) :: String.t()
  def asset_name(version, key_id), do: "platform.#{version}.#{key_id}.fw.enc"

  @spec parse_asset_name(String.t()) :: {:ok, %{version: String.t(), key_id: String.t()}} | :error
  def parse_asset_name(name) do
    ~r/^platform\.(.+)\.([0-9a-f]{6})\.fw\.enc$/
    |> Regex.run(name, capture: :all_but_first)
    |> case do
      [version, key_id] -> {:ok, %{version: version, key_id: key_id}}
      nil -> :error
    end
  end
end
