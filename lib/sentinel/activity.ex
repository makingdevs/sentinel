defmodule Sentinel.Activity do
  @moduledoc """
  Version 1 recalculable daily activity API, independent of LiveView and runtime cameras.

  `daily_summary(day, options)` accepts a Date or ISO calendar date and a keyword
  list with `:camera_id`, `:camera_page`, and optional `:as_of` (UTC DateTime).
  CST is fixed UTC−06:00. The window is [from, until), capped at as_of for today.
  Crossings use crossed_at; episodes use started_at; area photos use their capture
  timestamp. Photos are observations, never unique people or occupancy totals.
  All durable data comes from one SQL statement and one database read snapshot.
  as_of is a query cutoff, not a historical MVCC snapshot or immutable day close.
  Late inserts, corrections and retention may change subsequent results.
  """
  alias Sentinel.{LocalTime, Repo, VisitorCounting}
  alias Sentinel.Activity.{Filters, Query}

  def daily_summary(day, options \\ [])

  def daily_summary(day, options) when is_list(options) do
    if Keyword.keyword?(options) do
      summarize(day, options)
    else
      {:error, :invalid_filters}
    end
  end

  def daily_summary(_, _), do: {:error, :invalid_filters}

  defp summarize(day, options) do
    now = Keyword.get(options, :as_of, DateTime.utc_now())

    if match?(%DateTime{time_zone: "Etc/UTC"}, now) do
      attrs = %{
        "day" => day,
        "camera_id" => Keyword.get(options, :camera_id, ""),
        "branch_id" => Keyword.get(options, :branch_id, ""),
        "camera_page" => Keyword.get(options, :camera_page, 1)
      }

      with {:ok, filters} <-
             attrs |> Filters.changeset(now) |> Ecto.Changeset.apply_action(:validate) do
        load(filters, now, Keyword.get(options, :projection) == :dashboard)
      else
        {:error, _} -> {:error, :invalid_filters}
      end
    else
      {:error, :invalid_filters}
    end
  end

  defp load(filters, now, compact?) do
    from = LocalTime.midnight_utc(filters.day)
    day_end = LocalTime.midnight_utc(Date.add(filters.day, 1))
    until = if DateTime.compare(now, day_end) == :lt, do: now, else: day_end

    params = [
      DateTime.to_naive(from),
      DateTime.to_naive(until),
      filters.camera_id,
      (filters.camera_page - 1) * 20
    ]

    branch? = filters.branch_id != ""
    params = if branch?, do: params ++ [filters.branch_id], else: params

    case Repo.query(Query.sql(branch?, compact?), params) do
      {:ok, %{rows: [[data]]}} ->
        if data["selection_valid"],
          do: {:ok, Map.merge(data, metadata(filters, from, until, now))},
          else: {:error, :invalid_filters}

      {:error, _} ->
        {:error, :query_failed}
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :query_failed}
  end

  defp metadata(filters, from, until, now) do
    days = VisitorCounting.config(:retention_days, 7)

    %{
      "schema_version" => 1,
      "day" => Date.to_iso8601(filters.day),
      "calendar" => "CST UTC−06:00",
      "from" => DateTime.to_iso8601(from),
      "until" => DateTime.to_iso8601(until),
      "as_of" => DateTime.to_iso8601(now),
      "camera_id" => filters.camera_id,
      "branch_id" => filters.branch_id,
      "camera_page" => filters.camera_page,
      "page_size" => 20,
      "retention_days" => days,
      "retention_cutoff" => now |> DateTime.add(-days * 86_400) |> DateTime.to_iso8601(),
      "warnings" => [
        "Cruces: retención de #{days} días. Ceros históricos no certifican ausencia de actividad ni cobertura.",
        "Cifras recalculables de registros persistidos; las imágenes pueden dejar de estar disponibles."
      ],
      "metric_semantics" => %{
        "crossings" => "crossed_at; entry + exit",
        "episodes" => "started_at",
        "captures" => "initial + additional photos; not unique people"
      }
    }
  end
end
