defmodule Sentinel.MediaStorage.Local do
  @moduledoc "Local adapter with private roots, atomic writes and no symlink traversal."
  @behaviour Sentinel.MediaStorage
  alias Sentinel.MediaStorage

  @impl true
  def write(namespace, key, body, options) do
    with {:ok, target} <- path(namespace, key, options),
         :ok <- File.mkdir_p(Path.dirname(target)),
         :ok <- File.chmod(Path.dirname(target), 0o700) do
      temporary = target <> "." <> Base.encode16(:crypto.strong_rand_bytes(12)) <> ".tmp"

      result =
        with :ok <- File.write(temporary, body, [:binary, :exclusive, :sync]),
             :ok <- File.chmod(temporary, 0o600),
             :ok <- File.rename(temporary, target) do
          :ok
        end

      File.rm(temporary)
      result
    end
  end

  @impl true
  def read(namespace, key, options) do
    with {:ok, path} <- path(namespace, key, options),
         {:ok, %{type: :regular, size: size}} <- File.lstat(path),
         true <- size <= MediaStorage.limit(namespace),
         {:ok, file} <- File.open(path, [:read, :binary]) do
      try do
        case IO.binread(file, MediaStorage.limit(namespace) + 1) do
          body when is_binary(body) and byte_size(body) <= size -> {:ok, body}
          :eof -> {:ok, ""}
          {:error, _} = error -> error
          _ -> {:error, :oversized}
        end
      after
        File.close(file)
      end
    else
      false -> {:error, :oversized}
      {:ok, _} -> {:error, :unsafe_snapshot_path}
      {:error, _} = error -> error
    end
  end

  @impl true
  def delete(namespace, key, options) do
    with {:ok, path} <- path(namespace, key, options) do
      case File.rm(path) do
        {:error, :enoent} -> :ok
        result -> result
      end
    end
  end

  @impl true
  def list(namespace, options) do
    root = root(namespace, options)

    with :ok <- safe_root(root),
         :ok <- separate_roots(namespace, root, options),
         {:ok, keys} <- keys(root, "") do
      cursor = Keyword.get(options, :cursor, "") || ""
      prefix = Keyword.get(options, :prefix, "")
      size = Keyword.get(options, :page_size, 100)

      keys =
        keys
        |> Enum.filter(&(MediaStorage.validate_key(namespace, &1) == :ok))
        |> Enum.filter(&(String.starts_with?(&1, prefix) and &1 > cursor))
        |> Enum.sort()
        |> Enum.take(size + 1)

      objects =
        keys
        |> Enum.take(size)
        |> Enum.flat_map(fn key ->
          case File.lstat(Path.join(root, key), time: :posix) do
            {:ok, %{type: :regular} = stat} ->
              [%{key: key, size: stat.size, modified_at: stat.mtime}]

            _ ->
              []
          end
        end)

      {:ok, %{objects: objects, cursor: next_cursor(keys, size)}}
    end
  end

  defp next_cursor(keys, size) when length(keys) > size, do: Enum.at(keys, size - 1)
  defp next_cursor(_keys, _size), do: nil

  def path(namespace, key, options \\ []) do
    root = root(namespace, options)

    with :ok <- MediaStorage.validate_key(namespace, key),
         :ok <- safe_root(root),
         :ok <- separate_roots(namespace, root, options),
         path = Path.join(root, key),
         :ok <- no_symlinks(path) do
      {:ok, path}
    end
  end

  def root(namespace, options \\ []) do
    roots = Keyword.get(options, :roots, %{})

    case Map.fetch(roots, namespace) do
      {:ok, root} -> root
      :error -> default_root(namespace)
    end
  end

  defp default_root(:area_captures), do: Sentinel.AreaCaptures.Storage.root()
  defp default_root(:visitor_snapshots), do: Sentinel.VisitorCounting.Snapshots.root()
  defp default_root(:hls), do: Keyword.fetch!(Sentinel.Monitoring.config(), :hls_directory)

  defp safe_root(root) when is_binary(root) do
    static = Path.expand("priv/static")

    if Path.type(root) == :absolute and root == Path.expand(root) and root != "/" and
         not (root == static or String.starts_with?(root, static <> "/") or
                String.starts_with?(static, root <> "/")) do
      no_symlinks(root)
    else
      {:error, :unsafe_snapshot_path}
    end
  end

  defp safe_root(_), do: {:error, :unsafe_snapshot_path}

  defp separate_roots(namespace, path, options) do
    overlap? =
      Enum.any?([:area_captures, :visitor_snapshots, :hls] -- [namespace], fn other ->
        other = root(other, options)

        path == other or String.starts_with?(path, other <> "/") or
          String.starts_with?(other, path <> "/")
      end)

    if overlap?, do: {:error, :unsafe_snapshot_path}, else: :ok
  end

  defp no_symlinks(path) do
    case File.lstat(path) do
      {:ok, %{type: :symlink}} ->
        {:error, :unsafe_snapshot_path}

      {:error, reason} when reason != :enoent ->
        {:error, reason}

      _ ->
        parent = Path.dirname(path)
        check_parent(parent, path)
    end
  end

  defp check_parent(path, path), do: :ok
  defp check_parent(parent, _path), do: no_symlinks(parent)

  defp keys(root, prefix) do
    with {:ok, names} <- File.ls(Path.join(root, prefix)) do
      Enum.reduce_while(names, {:ok, []}, fn name, {:ok, acc} ->
        key = child_key(prefix, name)
        collect_key(File.lstat(Path.join(root, key)), root, key, acc)
      end)
    else
      {:error, :enoent} ->
        {:ok, []}

      error ->
        error
    end
  end

  defp child_key("", name), do: name
  defp child_key(prefix, name), do: prefix <> "/" <> name

  defp collect_key({:ok, %{type: :regular}}, _root, key, acc),
    do: {:cont, {:ok, [key | acc]}}

  defp collect_key({:ok, %{type: :directory}}, root, key, acc) do
    case keys(root, key) do
      {:ok, children} -> {:cont, {:ok, children ++ acc}}
      error -> {:halt, error}
    end
  end

  defp collect_key({:ok, _}, _root, _key, acc), do: {:cont, {:ok, acc}}
  defp collect_key({:error, :enoent}, _root, _key, acc), do: {:cont, {:ok, acc}}
  defp collect_key(error, _root, _key, _acc), do: {:halt, error}
end
