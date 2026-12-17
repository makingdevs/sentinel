defmodule Sentinel.MediaStorage.Transfer do
  @moduledoc "Resumable copy/verification/restoration of DB-referenced JPEGs; never deletes originals."
  alias Sentinel.{MediaStorage, Repo}
  alias Sentinel.MediaStorage.{Inventory, Local, Manifest}

  def run(mode, path, options \\ []) when mode in [:copy, :verify, :restore, :reconcile] do
    with {:ok, config} <- Sentinel.MediaStorage.S3.configuration(options) do
      header = %{
        "version" => 1,
        "mode" => manifest_mode(mode),
        "bucket" => config[:bucket],
        "region" => config[:region],
        "prefix" => config[:s3_prefix],
        "roots" =>
          Map.new([:area_captures, :visitor_snapshots], &{to_string(&1), Local.root(&1, options)})
      }

      lock = "sentinel-media-transfer:" <> Path.expand(path)

      Repo.checkout(
        fn ->
          case Repo.query("SELECT pg_try_advisory_lock(hashtextextended($1, 0))", [lock]) do
            {:ok, %{rows: [[true]]}} ->
              try do
                Manifest.with_open(path, header, fn journal ->
                  execute(mode, journal, options)
                end)
              after
                Repo.query("SELECT pg_advisory_unlock(hashtextextended($1, 0))", [lock])
              end

            _ ->
              {:error, :transfer_locked}
          end
        end,
        timeout: :infinity
      )
    end
  end

  defp manifest_mode(:reconcile), do: "copy"
  defp manifest_mode(mode), do: to_string(mode)

  defp execute(:reconcile, journal, options), do: reconcile(journal, options)
  defp execute(mode, journal, options), do: transfer(mode, journal, options)

  defp namespace("area_captures"), do: :area_captures
  defp namespace(_name), do: :visitor_snapshots

  defp reconcile(journal, options) do
    Enum.reduce_while(journal.entries, {:ok, %{tracked: 0}}, fn
      {{name, key}, _entry}, {:ok, report} when name in ["area_captures", "visitor_snapshots"] ->
        namespace = namespace(name)

        with :ok <- MediaStorage.validate_key(namespace, key),
             :ok <-
               Sentinel.MediaStorage.Cleanup.register_replica(
                 namespace,
                 key,
                 Keyword.put(options, :backend, :s3)
               ) do
          {:cont, {:ok, %{tracked: report.tracked + 1}}}
        else
          error -> {:halt, error}
        end

      _, _ ->
        {:halt, {:error, :invalid_manifest}}
    end)
  end

  defp transfer(mode, journal, options) do
    limit = Keyword.get(options, :limit, :infinity)

    references = references(limit)
    concurrency = options |> Keyword.get(:concurrency, 4) |> validate_concurrency!()

    result =
      references
      |> Stream.chunk_every(concurrency)
      |> Enum.reduce_while({:ok, journal, %{verified: 0, skipped: 0, bytes: 0}}, fn group,
                                                                                    {:ok, journal,
                                                                                     report} ->
        {journal, jobs} =
          Enum.reduce(group, {journal, []}, fn {namespace, key}, {journal, jobs} ->
            previous = Map.get(journal.entries, {to_string(namespace), key}, %{})

            entry =
              Map.merge(previous, %{
                "namespace" => to_string(namespace),
                "key" => key,
                "attempt" => Map.get(previous, "attempt", 0) + 1,
                "state" => "started",
                "at" => DateTime.to_iso8601(DateTime.utc_now())
              })

            case Manifest.append(journal, entry) do
              {:ok, journal} ->
                {journal, [{namespace, key, previous, entry} | jobs]}

              {:error, reason} ->
                raise "Cannot persist media transfer attempt: #{inspect(reason)}"
            end
          end)

        results =
          jobs
          |> Enum.reverse()
          |> Task.async_stream(
            fn {namespace, key, previous, entry} ->
              {entry, transfer_one(mode, namespace, key, previous, options)}
            end,
            max_concurrency: concurrency,
            timeout: :infinity
          )

        {journal, report, errors} =
          Enum.reduce(results, {journal, report, []}, fn
            {:ok, {entry, result}}, acc -> finish_result(entry, result, acc, mode, options)
          end)

        case errors do
          [] -> {:cont, {:ok, journal, report}}
          [error | _] -> {:halt, {:error, error}}
        end
      end)

    case result do
      {:ok, _, report} -> {:ok, report}
      error -> error
    end
  end

  defp references(:infinity), do: Inventory.references()
  defp references(limit), do: Enum.take(Inventory.references(), limit)

  defp validate_concurrency!(concurrency) when is_integer(concurrency) and concurrency in 1..8,
    do: concurrency

  defp validate_concurrency!(_concurrency),
    do: raise(ArgumentError, "concurrency must be 1..8")

  defp transfer_one(mode, namespace, key, previous, options) do
    with {:ok, body} <- source(mode, namespace, key, options),
         digest = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower),
         :ok <- unchanged(previous, digest),
         {:ok, status} <- copy(mode, namespace, key, body, previous, options) do
      {:ok, status, digest, byte_size(body)}
    end
  end

  defp finish_result(
         entry,
         {:ok, status, digest, size},
         {journal, report, errors} = acc,
         mode,
         options
       ) do
    with :ok <- register_replica(mode, entry, options) do
      {:ok, journal} =
        Manifest.append(
          journal,
          Map.merge(entry, %{"state" => "verified", "sha256" => digest, "bytes" => size})
        )

      report = report |> Map.update!(status, &(&1 + 1)) |> Map.update!(:bytes, &(&1 + size))
      notify_progress(Keyword.get(options, :progress), report)
      {journal, report, errors}
    else
      {:error, reason} -> finish_result(entry, {:error, reason}, acc, mode, options)
    end
  end

  defp finish_result(entry, {:error, reason}, {journal, report, errors}, _mode, _options) do
    {:ok, journal} =
      Manifest.append(
        journal,
        Map.merge(entry, %{"state" => "failed", "error" => inspect(reason)})
      )

    {journal, report,
     [
       %{namespace: entry["namespace"], key: entry["key"], reason: reason, report: report}
       | errors
     ]}
  end

  defp notify_progress(callback, _report) when callback in [nil, false], do: nil
  defp notify_progress(callback, report), do: callback.(report)

  defp register_replica(mode, %{"namespace" => name, "key" => key}, options)
       when mode in [:copy, :restore] do
    namespace = namespace(name)

    Sentinel.MediaStorage.Cleanup.register_replica(
      namespace,
      key,
      Keyword.put(options, :backend, :s3)
    )
  end

  defp register_replica(_, _, _), do: :ok

  defp source(:restore, namespace, key, options),
    do: MediaStorage.read(namespace, key, Keyword.put(options, :backend, :s3))

  defp source(_, namespace, key, options),
    do: MediaStorage.read(namespace, key, Keyword.put(options, :backend, :local))

  defp unchanged(%{"sha256" => digest}, digest), do: :ok
  defp unchanged(%{"sha256" => _}, _), do: {:error, :source_changed}
  defp unchanged(_, _), do: :ok

  defp copy(:copy, _namespace, _key, _body, %{"state" => "verified"}, _options),
    do: {:ok, :skipped}

  defp copy(mode, namespace, key, body, _previous, options) do
    target = Keyword.put(options, :backend, target_backend(mode))

    case MediaStorage.read(namespace, key, target) do
      {:ok, ^body} ->
        {:ok, :verified}

      {:ok, _} ->
        {:error, :integrity_mismatch}

      {:error, :enoent} when mode != :verify ->
        with :ok <- MediaStorage.write(namespace, key, body, target),
             {:ok, copied} <- MediaStorage.read(namespace, key, target) do
          verify_digest(:crypto.hash(:sha256, copied), :crypto.hash(:sha256, body))
        end

      error ->
        error
    end
  end

  defp target_backend(:restore), do: :local
  defp target_backend(_mode), do: :s3

  defp verify_digest(digest, digest), do: {:ok, :verified}
  defp verify_digest(_copied, _original), do: {:error, :integrity_mismatch}
end
