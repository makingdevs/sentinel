defmodule Sentinel.MediaStorage do
  @moduledoc "Private, bounded media objects. Switching backends is an explicit operational step."

  @type namespace :: :area_captures | :visitor_snapshots | :hls
  @type page :: %{objects: [map()], cursor: String.t() | nil}
  @callback write(namespace(), String.t(), binary(), keyword()) :: :ok | {:error, term()}
  @callback read(namespace(), String.t(), keyword()) :: {:ok, binary()} | {:error, term()}
  @callback delete(namespace(), String.t(), keyword()) :: :ok | {:error, term()}
  @callback list(namespace(), keyword()) :: {:ok, page()} | {:error, term()}

  def config, do: Application.get_env(:sentinel, :media_storage, [])
  def backend, do: Keyword.get(config(), :backend, :local)
  def limit(:hls), do: 33_554_432
  def limit(namespace) when namespace in [:area_captures, :visitor_snapshots], do: 8_388_608

  def write(namespace, key, body, options \\ []) do
    with :ok <- validate_key(namespace, key),
         :ok <- validate_body(namespace, body) do
      adapter(options).write(namespace, key, body, options)
    end
  end

  def read(namespace, key, options \\ []) do
    with :ok <- validate_key(namespace, key) do
      adapter(options).read(namespace, key, options)
    end
  end

  def delete(namespace, key, options \\ []) do
    with :ok <- validate_key(namespace, key) do
      adapter(options).delete(namespace, key, options)
    end
  end

  def list(namespace, options \\ []) do
    prefix = Keyword.get(options, :prefix, "")
    size = Keyword.get(options, :page_size, 100)
    cursor = Keyword.get(options, :cursor)

    if namespace in [:area_captures, :visitor_snapshots, :hls] and
         is_binary(prefix) and safe_prefix?(prefix) and is_integer(size) and size in 1..1000 and
         (is_nil(cursor) or (is_binary(cursor) and byte_size(cursor) <= 4096)) do
      adapter(options).list(namespace, options)
    else
      {:error, :invalid_listing}
    end
  end

  def validate_key(namespace, key)
      when namespace in [:area_captures, :visitor_snapshots] and is_binary(key) do
    if Regex.match?(~r/\A[0-9a-f]{64}\.jpg\z/, key),
      do: :ok,
      else: {:error, :unsafe_snapshot_path}
  end

  def validate_key(:hls, key) when is_binary(key) and byte_size(key) <= 1024 do
    if safe_prefix?(key) and Regex.match?(~r/\A[a-zA-Z0-9_\/-]+\.(m3u8|m4s|mp4)\z/, key),
      do: :ok,
      else: {:error, :unsafe_media_path}
  end

  def validate_key(_, _), do: {:error, :unsafe_media_path}

  defp safe_prefix?(prefix) do
    byte_size(prefix) <= 1024 and not String.starts_with?(prefix, "/") and
      not String.contains?(prefix, ["..", "//", "\\", <<0>>])
  end

  defp validate_body(namespace, body) when is_binary(body) do
    if byte_size(body) in 1..limit(namespace), do: :ok, else: {:error, :oversized}
  end

  defp validate_body(_, _), do: {:error, :oversized}

  defp adapter(options) do
    case Keyword.get(options, :backend, backend()) do
      :local -> Sentinel.MediaStorage.Local
      :s3 -> Sentinel.MediaStorage.S3
    end
  end
end
