defmodule Sentinel.AreaCaptures.Storage do
  @moduledoc "Private flat snapshot namespace. The root must be owned exclusively by Sentinel."
  alias Sentinel.AreaCaptures

  def root, do: AreaCaptures.config(:root, Path.expand("tmp/area-captures"))
  def new_key, do: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower) <> ".jpg"

  def path(key) when is_binary(key) do
    root = root()
    static = Path.expand("priv/static")

    with true <- Path.type(root) == :absolute,
         true <- root == Path.expand(root),
         false <- root == "/" or String.starts_with?(static, root <> "/"),
         false <- root == static or String.starts_with?(root, static <> "/"),
         false <- overlaps?(root, Sentinel.VisitorCounting.Snapshots.root()),
         true <- Regex.match?(~r/\A[0-9a-f]{64}\.jpg\z/, key),
         :ok <- no_symlinks(Path.expand(root)),
         path = Path.join(root, key),
         :ok <- no_symlinks(path) do
      {:ok, path}
    else
      _ -> {:error, :unsafe_snapshot_path}
    end
  end

  def path(_), do: {:error, :unsafe_snapshot_path}

  def write(key, jpeg) do
    with :ok <- validate_backend_path(key) do
      Sentinel.MediaStorage.write(:area_captures, key, jpeg)
    end
  end

  def read(key) do
    with :ok <- validate_backend_path(key) do
      Sentinel.MediaStorage.read(:area_captures, key)
    end
  end

  def delete(key) do
    with :ok <- validate_backend_path(key) do
      Sentinel.MediaStorage.delete(:area_captures, key)
    end
  end

  defp validate_backend_path(key) do
    case Sentinel.MediaStorage.backend() do
      :local ->
        case path(key) do
          {:ok, _} -> :ok
          error -> error
        end

      :s3 ->
        Sentinel.MediaStorage.validate_key(:area_captures, key)
    end
  end

  defp overlaps?(a, b),
    do: a == b or String.starts_with?(a, b <> "/") or String.starts_with?(b, a <> "/")

  defp no_symlinks(path) do
    case File.lstat(path) do
      {:ok, %{type: :symlink}} ->
        {:error, :symlink}

      {:error, reason} when reason != :enoent ->
        {:error, reason}

      _ ->
        parent = Path.dirname(path)

        cond do
          parent == path -> :ok
          true -> no_symlinks(parent)
        end
    end
  end
end
