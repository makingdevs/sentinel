defmodule Sentinel.OperationalReports do
  @moduledoc """
  Recalculable operational report, restricted to disjoint sidewalk measurements.
  Both crossing directions measure exterior flow. There are no independent
  access sources, so entries, exits and capture index are unavailable.
  Calendar: fixed CST, 08:00 inclusive to 21:00 exclusive. Raw observations and
  archived compact facts share one SQL read snapshot; cutoff is not a closed book.
  """
  alias Sentinel.{Repo, VisitorCounting}
  alias Sentinel.OperationalReports.{Filters, Query}

  def report(attrs \\ %{}, options \\ [])

  def report(attrs, options) when is_map(attrs) and is_list(options) do
    now = Keyword.get(options, :now, DateTime.utc_now())

    with {:ok, filters} <-
           attrs |> Filters.changeset(now) |> Ecto.Changeset.apply_action(:validate) do
      load(filters)
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :query_failed}
  end

  def report(_, _), do: {:error, :invalid_filters}

  defp load(filters) do
    windows = Filters.windows(filters)

    params =
      Enum.map(
        [windows.from, windows.until, windows.base_from, windows.base_until],
        &DateTime.to_naive/1
      ) ++
        [filters.branch_id, filters.camera_id, filters.zone_id]

    case Repo.query(Query.sql(), params) do
      {:ok, %{rows: [[data]]}} -> {:ok, build(data, filters, windows)}
      {:error, _} -> {:error, :query_failed}
    end
  end

  @bin_fields ~w(period camera_id branch_id certified local_day local_hour rule_revision opening_hour closing_hour crossings expected_seconds covered_seconds)

  defp build(data, filters, windows) do
    # Positional transport avoids repeated JSON keys and wide row sorts in SQL.
    bins = Enum.map(data["bins"], &Map.new(Enum.zip(@bin_fields, &1)))

    threshold =
      Application.get_env(:sentinel, :operational_reports, [])
      |> Keyword.get(:coverage_threshold, 0.95)

    current = Enum.filter(bins, &(&1["period"] == "current"))
    base = Enum.filter(bins, &(&1["period"] == "base"))
    names = Map.new(data["branches"], &{&1["id"], &1["name"]})
    sources = data["sources"]
    camera_metadata = Map.new(sources, &{&1["id"], &1})
    rows = group_rows(current, base, "branch_id", names, threshold)

    cameras =
      group_rows(
        current,
        base,
        "camera_id",
        Map.new(sources, &{&1["id"], &1["label"]}),
        threshold
      )
      |> Enum.map(fn camera ->
        metadata = Map.get(camera_metadata, camera.id, %{})
        Map.put(camera, :color, metadata["color"] || "slate")
      end)

    summary = compare(current, base, threshold)
    hourly = series(current, "hour")

    peak =
      hourly
      |> Enum.filter(&(&1.crossings > 0))
      |> Enum.sort_by(&{-&1.crossings, &1.key})
      |> List.first()

    areas =
      data["areas"]
      |> Enum.filter(&(&1["period"] == "current"))
      |> Enum.map(fn area ->
        metadata = Map.get(camera_metadata, area["camera_id"], %{})

        Map.merge(area, %{
          "camera_label" => metadata["label"] || area["camera_id"],
          "camera_color" => metadata["color"] || "slate"
        })
      end)

    ranking =
      rows
      |> Enum.filter(
        &(&1.eligible and (filters.rank_by == "crossings" or not is_nil(&1.variation)))
      )
      |> Enum.sort_by(fn row ->
        {-if(filters.rank_by == "crossings", do: row.crossings, else: row.variation), row.label}
      end)
      |> Enum.with_index(1)
      |> Enum.map(fn {row, rank} -> Map.put(row, :rank, rank) end)

    %{
      schema_version: 1,
      filters: Filters.params(filters),
      from: filters.from,
      until: filters.until,
      as_of: DateTime.to_iso8601(filters.as_of),
      calendar: "CST UTC−06:00",
      schedule: "08:00–21:00",
      comparison_shift_days: windows.shift_days,
      summary: summary,
      branches: rows,
      cameras: cameras,
      series: series(current, filters.granularity),
      daily_activity: series(current, "day"),
      branch_series:
        Enum.map(rows, fn row ->
          %{
            id: row.id,
            label: row.label,
            series:
              current
              |> Enum.filter(&(&1["branch_id"] == row.id))
              |> series(filters.granularity)
          }
        end),
      area_rhythm: area_rhythm(data["area_rhythm"], sources, filters.granularity),
      areas: areas,
      image_density: density(data["densities"], "crossings", windows.until),
      area_density: density(data["densities"], "areas", windows.until),
      hourly_analysis:
        Enum.map(data["hourly_analysis"], fn bin ->
          Map.put(
            bin,
            "observed",
            bin["in_scope"] and
              Enum.any?(Date.range(filters.from, filters.until), fn day ->
                DateTime.compare(
                  DateTime.add(Sentinel.LocalTime.midnight_utc(day), bin["hour"] * 3600),
                  windows.until
                ) == :lt
              end)
          )
        end),
      peak: peak,
      ranking: ranking,
      heatmap: heatmap(current),
      options: %{branches: data["branches"], cameras: sources},
      first_available: data["first_available"],
      first_certified: data["first_certified"],
      coverage_threshold: threshold,
      entries: nil,
      exits: nil,
      capture_index: nil,
      findings: findings(summary, peak),
      warnings: [
        "Cruces observados de banqueta; ambas direcciones. No son personas únicas, entradas ni ventas.",
        "Cobertura desconocida no equivale a cero actividad. Atribución previa a las revisiones: sucursal inicial, sin certificación histórica.",
        "Cruces sin preservar fuera de la retención de #{VisitorCounting.config(:retention_days, 7)} días no se reconstruyen. Cifras recalculables.",
        "Áreas: evidencia visual por zona y revisión; no se infiere permanencia individual ni aforo real."
      ]
    }
  end

  defp density(bins, kind, cutoff) do
    bins
    |> Enum.filter(&(&1["kind"] == kind))
    |> Enum.map(fn bin ->
      {:ok, from} = NaiveDateTime.from_iso8601(bin["from_at"])
      {:ok, until} = NaiveDateTime.from_iso8601(bin["until_at"])
      from = DateTime.from_naive!(from, "Etc/UTC")
      until = DateTime.from_naive!(until, "Etc/UTC")

      in_scope? =
        Enum.any?(
          Date.range(Sentinel.LocalTime.date(from), Sentinel.LocalTime.date(until)),
          fn day ->
            opening = DateTime.add(Sentinel.LocalTime.midnight_utc(day), 8 * 3600)
            closing = DateTime.add(opening, 13 * 3600)
            DateTime.compare(opening, until) == :lt and DateTime.compare(closing, from) == :gt
          end
        )

      Map.merge(bin, %{
        "in_scope" => in_scope?,
        "partial" => DateTime.compare(until, cutoff) == :eq
      })
    end)
  end

  defp area_rhythm(rows, sources, granularity) do
    camera_labels = Map.new(sources, &{&1["id"], &1["label"]})

    rows =
      Enum.map(rows, fn row ->
        key =
          if granularity == "hour",
            do:
              row["local_day"] <>
                " " <> String.pad_leading(to_string(row["local_hour"]), 2, "0") <> ":00",
            else: row["local_day"]

        Map.put(row, "key", key)
      end)

    keys = rows |> Enum.map(& &1["key"]) |> Enum.uniq() |> Enum.sort()

    zones =
      rows
      |> Enum.group_by(fn row ->
        {row["camera_id"], row["branch_id"], row["zone_id"], row["zone_revision"],
         row["zone_name"]}
      end)
      |> Enum.sort_by(fn {{camera_id, _, zone_id, revision, name}, _} ->
        {name, camera_id, zone_id, revision}
      end)
      |> Enum.with_index(1)
      |> Enum.map(fn {{{camera_id, branch_id, zone_id, revision, name}, entries}, index} ->
        values = Map.new(entries, &{&1["key"], &1})

        %{
          id: "#{camera_id}:#{zone_id}:#{revision}",
          chart_id: index,
          camera_id: camera_id,
          branch_id: branch_id,
          zone_id: zone_id,
          zone_revision: revision,
          label: "#{name} · #{Map.get(camera_labels, camera_id, camera_id)}",
          series: Enum.map(keys, &area_bin(&1, Map.get(values, &1)))
        }
      end)

    totals_by_key =
      rows
      |> Enum.group_by(& &1["key"])
      |> Map.new(fn {key, entries} ->
        total =
          Enum.reduce(entries, area_bin(key, nil), fn row, total ->
            Enum.reduce([:photos, :initial, :additional], total, fn field, acc ->
              Map.update!(acc, field, &(&1 + row[Atom.to_string(field)]))
            end)
          end)

        {key, total}
      end)

    totals = Enum.map(keys, &Map.fetch!(totals_by_key, &1))

    %{series: totals, zones: zones}
  end

  defp area_bin(key, nil), do: %{key: key, photos: 0, initial: 0, additional: 0}

  defp area_bin(key, row) do
    %{
      key: key,
      photos: row["photos"],
      initial: row["initial"],
      additional: row["additional"]
    }
  end

  defp group_rows(current, base, key, labels, threshold) do
    ids = Enum.map(current ++ base, & &1[key]) |> Enum.uniq() |> Enum.sort()

    Enum.map(ids, fn id ->
      a = Enum.filter(current, &(&1[key] == id))
      b = Enum.filter(base, &(&1[key] == id))
      compare(a, b, threshold) |> Map.merge(%{id: id, label: Map.get(labels, id, to_string(id))})
    end)
  end

  defp signature(bin),
    do: {bin["camera_id"], bin["rule_revision"], bin["opening_hour"], bin["closing_hour"]}

  defp compare(current, base, threshold) do
    actual = totals(current)
    previous = totals(base)
    same_sources? = MapSet.new(current, &signature/1) == MapSet.new(base, &signature/1)

    eligible =
      actual.expected_seconds > 0 and previous.expected_seconds > 0 and
        actual.coverage >= threshold and previous.coverage >= threshold and
        actual.certified and previous.certified and same_sources? and
        abs(actual.expected_seconds - previous.expected_seconds) < 0.001

    difference = actual.crossings - previous.crossings

    Map.merge(actual, %{
      base: previous.crossings,
      difference: difference,
      variation: if(previous.crossings > 0, do: 100.0 * difference / previous.crossings),
      eligible: eligible,
      comparison: if(eligible, do: "comparable", else: "exploratoria"),
      base_coverage: previous.coverage,
      base_expected_seconds: previous.expected_seconds
    })
  end

  defp totals(bins) do
    expected = sum(bins, "expected_seconds")
    covered = sum(bins, "covered_seconds")
    coverage = if expected > 0, do: min(1.0, covered / expected), else: 0.0

    %{
      crossings: sum(bins, "crossings"),
      expected_seconds: expected,
      covered_seconds: covered,
      coverage: coverage,
      certified: bins != [] and Enum.all?(bins, & &1["certified"]),
      quality:
        cond do
          expected > 0 and covered >= expected -> "completa"
          covered > 0 -> "parcial"
          true -> "desconocida"
        end
    }
  end

  defp series(bins, granularity) do
    bins
    |> Enum.group_by(fn b ->
      if granularity == "hour",
        do:
          b["local_day"] <> " " <> String.pad_leading(to_string(b["local_hour"]), 2, "0") <> ":00",
        else: b["local_day"]
    end)
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {key, bins} -> Map.put(totals(bins), :key, key) end)
  end

  defp heatmap(bins) do
    if bins |> Enum.map(& &1["local_day"]) |> Enum.uniq() |> length() >= 7 do
      bins
      |> Enum.group_by(fn b ->
        {Date.day_of_week(Date.from_iso8601!(b["local_day"])), b["local_hour"]}
      end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(fn {{day, hour}, items} ->
        Map.merge(totals(items), %{day: day, hour: hour, id: "#{day}-#{hour}"})
      end)
    else
      []
    end
  end

  defp sum(bins, key), do: Enum.reduce(bins, 0, &(&1[key] + &2))

  defp findings(summary, peak) do
    [
      if(peak,
        do:
          "Mayor flujo de banqueta: #{Sentinel.LocalTime.display_date(String.slice(peak.key, 0, 10))} #{String.slice(peak.key, 11, 5)}, #{peak.crossings} cruces registrados.",
        else: "Sin cruces registrados en el horario seleccionado."
      ),
      if(summary.eligible,
        do: "Diferencia de #{summary.difference} cruces frente al periodo comparable.",
        else:
          "Comparación exploratoria: faltan cobertura o fuentes equivalentes. No se habilita ranking de desempeño."
      )
    ]
  end
end
