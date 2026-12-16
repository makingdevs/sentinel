defmodule Sentinel.MediaStorage.Inventory do
  @moduledoc "Read-only inventory of active image references and local disk discrepancies."
  alias Sentinel.{MediaStorage, Repo}
  alias Sentinel.MediaStorage.Local

  def references do
    Stream.resource(fn -> {[:area_captures, :visitor_snapshots], ""} end, &next/1, fn _ -> :ok end)
  end

  def scan(options \\ []) do
    initial = %{
      references: 0,
      bytes: 0,
      missing: [],
      unsafe: [],
      orphans: [],
      unexpected: [],
      namespaces: %{area_captures: 0, visitor_snapshots: 0}
    }

    report =
      Enum.reduce(references(), initial, fn {namespace, key}, report ->
        report = %{
          report
          | references: report.references + 1,
            namespaces: Map.update!(report.namespaces, namespace, &(&1 + 1))
        }

        case MediaStorage.read(namespace, key, Keyword.put(options, :backend, :local)) do
          {:ok, body} -> %{report | bytes: report.bytes + byte_size(body)}
          {:error, :enoent} -> %{report | missing: [{namespace, key} | report.missing]}
          {:error, reason} -> %{report | unsafe: [{namespace, key, reason} | report.unsafe]}
        end
      end)

    Enum.reduce([:area_captures, :visitor_snapshots], report, &disk(&1, &2, options))
  end

  defp next({[], _}), do: {:halt, nil}

  defp next({[namespace | rest] = namespaces, cursor}) do
    sql =
      case namespace do
        :area_captures ->
          "SELECT snapshot_key FROM (SELECT snapshot_key FROM area_capture_episodes UNION SELECT snapshot_key FROM area_capture_images) refs WHERE snapshot_key > $1 ORDER BY snapshot_key LIMIT 100"

        :visitor_snapshots ->
          "SELECT DISTINCT snapshot_key FROM passage_events WHERE snapshot_key > $1 ORDER BY snapshot_key LIMIT 100"
      end

    case Repo.query(sql, [cursor]) do
      {:ok, %{rows: []}} ->
        next({rest, ""})

      {:ok, %{rows: rows}} ->
        keys = Enum.map(rows, &hd/1)
        {Enum.map(keys, &{namespace, &1}), {namespaces, List.last(keys)}}

      {:error, _} ->
        raise "Unable to enumerate media references"
    end
  end

  defp disk(namespace, report, options) do
    root = Local.root(namespace, options)
    probe = String.duplicate("0", 64) <> ".jpg"

    with {:ok, _} <- Local.path(namespace, probe, options), {:ok, names} <- File.ls(root) do
      {regular, report} =
        Enum.reduce(names, {[], report}, fn name, {regular, report} ->
          case File.lstat(Path.join(root, name)) do
            {:ok, %{type: :symlink}} ->
              {regular, %{report | unsafe: [{namespace, name, :symlink} | report.unsafe]}}

            {:ok, %{type: :regular}} ->
              cond do
                MediaStorage.validate_key(namespace, name) == :ok -> {[name | regular], report}
                String.ends_with?(name, [".tmp", ".pending"]) -> {regular, report}
                true -> {regular, %{report | unexpected: [{namespace, name} | report.unexpected]}}
              end

            {:error, :enoent} ->
              {regular, report}

            _ ->
              {regular, %{report | unexpected: [{namespace, name} | report.unexpected]}}
          end
        end)

      Enum.reduce(Enum.chunk_every(regular, 100), report, fn keys, report ->
        sql =
          case namespace do
            :area_captures ->
              "SELECT snapshot_key FROM area_capture_episodes WHERE snapshot_key = ANY($1::text[]) UNION SELECT snapshot_key FROM area_capture_images WHERE snapshot_key = ANY($1::text[])"

            :visitor_snapshots ->
              "SELECT DISTINCT snapshot_key FROM passage_events WHERE snapshot_key = ANY($1::text[])"
          end

        case Repo.query(sql, [keys]) do
          {:ok, %{rows: rows}} ->
            referenced = MapSet.new(rows, &hd/1)

            orphans =
              keys |> Enum.reject(&MapSet.member?(referenced, &1)) |> Enum.map(&{namespace, &1})

            %{report | orphans: orphans ++ report.orphans}

          {:error, _} ->
            raise "Unable to reconcile disk references"
        end
      end)
    else
      {:error, :enoent} -> report
      {:error, reason} -> %{report | unsafe: [{namespace, "root", reason} | report.unsafe]}
    end
  end
end
