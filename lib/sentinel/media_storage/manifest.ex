defmodule Sentinel.MediaStorage.Manifest do
  @moduledoc "Private, fsynced JSON-lines transfer journal; ignores only an incomplete final write."

  @max_size 67_108_864

  def with_open(path, header, fun) do
    path = Path.expand(path)

    with :ok <- safe_path(path),
         :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- create(path, header),
         {:ok, %{size: size}} <- File.stat(path),
         true <- size <= @max_size,
         {:ok, bytes} <- File.read(path),
         true <- byte_size(bytes) <= @max_size,
         {:ok, entries, offset} <- decode(bytes, header),
         {:ok, file} <- File.open(path, [:read, :write, :binary]) do
      try do
        {:ok, _} = :file.position(file, offset)
        :ok = :file.truncate(file)
        :ok = File.chmod(path, 0o600)
        fun.(%{file: file, entries: entries})
      after
        File.close(file)
      end
    else
      false -> {:error, :manifest_too_large}
      {:error, _} = error -> error
    end
  end

  def append(journal, entry) do
    with :ok <- IO.binwrite(journal.file, Jason.encode!(entry) <> "\n"),
         :ok <- :file.sync(journal.file) do
      key = {entry["namespace"], entry["key"]}
      {:ok, %{journal | entries: Map.put(journal.entries, key, entry)}}
    end
  end

  defp create(path, header) do
    case File.open(path, [:write, :exclusive, :binary]) do
      {:ok, file} ->
        try do
          with :ok <- File.chmod(path, 0o600),
               :ok <- IO.binwrite(file, Jason.encode!(header) <> "\n"),
               :ok <- :file.sync(file),
               do: :ok
        after
          File.close(file)
        end

      {:error, :eexist} ->
        :ok

      error ->
        error
    end
  end

  defp decode(bytes, header) do
    lines = String.split(bytes, "\n")
    complete = Enum.drop(lines, -1)
    offset = Enum.reduce(complete, 0, &(byte_size(&1) + 1 + &2))

    case complete do
      [first | entries] ->
        with {:ok, ^header} <- Jason.decode(first) do
          Enum.reduce_while(entries, {:ok, %{}, offset}, fn line, {:ok, acc, offset} ->
            case Jason.decode(line) do
              {:ok, %{"namespace" => namespace, "key" => key, "state" => state} = entry}
              when is_binary(namespace) and is_binary(key) and
                     state in ["started", "verified", "failed"] ->
                {:cont, {:ok, Map.put(acc, {namespace, key}, entry), offset}}

              _ ->
                {:halt, {:error, :invalid_manifest}}
            end
          end)
        else
          _ -> {:error, :manifest_target_mismatch}
        end

      _ ->
        {:error, :invalid_manifest}
    end
  end

  defp safe_path(path) do
    static = Path.expand("priv/static")

    if path == static or String.starts_with?(path, static <> "/") do
      {:error, :unsafe_manifest_path}
    else
      no_symlinks(path)
    end
  end

  defp no_symlinks(path) do
    case File.lstat(path) do
      {:ok, %{type: :symlink}} ->
        {:error, :unsafe_manifest_path}

      {:error, reason} when reason != :enoent ->
        {:error, reason}

      _ ->
        parent = Path.dirname(path)
        if parent == path, do: :ok, else: no_symlinks(parent)
    end
  end
end
