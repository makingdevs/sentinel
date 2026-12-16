defmodule Sentinel.OperationalReports.CSV do
  @moduledoc "UTF-8 tidy CSV with explicit units and formula-safe catalog text."
  @columns ~w(section source metric value unit coverage comparison from until as_of calendar schedule)
  def encode(report) do
    metadata = [report.from, report.until, report.as_of, report.calendar, report.schedule]
    summary = metrics("summary", "all", report.summary)

    unavailable =
      for metric <- ~w(entries exits capture_index),
          do: ["summary", "all", metric, "No disponible", "sin fuente de acceso", "desconocida"]

    rows =
      summary ++
        unavailable ++
        Enum.map(report.filters, fn {key, value} ->
          ["metadata", "all", "filter_" <> key, value, "selección", report.summary.quality]
        end) ++
        Enum.flat_map(report.branches, &metrics("branch", &1.label, &1)) ++
        Enum.flat_map(report.cameras, &metrics("camera", &1.id, &1)) ++
        Enum.flat_map(report.series, &metrics("series", &1.key, &1)) ++
        analysis_rows(report) ++
        Enum.map(
          report.warnings,
          &["metadata", "all", "warning", &1, "texto", report.summary.quality]
        ) ++
        [
          [
            "metadata",
            "all",
            "first_available",
            report.first_available || "sin datos",
            "UTC",
            "desconocida"
          ],
          [
            "metadata",
            "all",
            "comparison_shift_days",
            report.comparison_shift_days,
            "días",
            report.summary.comparison
          ],
          [
            "metadata",
            "all",
            "coverage_threshold",
            report.coverage_threshold,
            "proporción",
            "configuración"
          ]
        ]

    comparisons =
      Map.new(report.branches, &{{"branch", &1.label}, &1.comparison})
      |> Map.merge(Map.new(report.cameras, &{{"camera", &1.id}, &1.comparison}))

    encoded =
      Enum.map(rows, fn [section, source | _] = row ->
        comparison = Map.get(comparisons, {section, source}, report.summary.comparison)
        line(row ++ [comparison] ++ metadata)
      end)

    [line(@columns) | encoded] |> IO.iodata_to_binary()
  end

  defp analysis_rows(report) do
    hourly =
      for bin <- report.hourly_analysis, metric <- ~w(crossings initial additional) do
        [
          "hourly_analysis",
          "#{bin["hour"]}:00",
          metric,
          if(bin["in_scope"], do: bin[metric], else: "Fuera de alcance"),
          if(metric == "crossings", do: "eventos de cruce", else: "fotos de áreas"),
          "desconocida"
        ]
      end

    densities =
      for {kind, bins} <- [
            {"crossing_images", report.image_density},
            {"area_photos", report.area_density}
          ],
          bin <- bins do
        [
          kind,
          bin["from_at"] <> "/" <> bin["until_at"],
          "images",
          bin["count"],
          "imágenes conservadas",
          "desconocida"
        ]
      end

    area_rhythm =
      for zone <- report.area_rhythm.zones,
          bin <- zone.series,
          {metric, field} <- [
            {:photos, "photos"},
            {:initial, "initial"},
            {:additional, "additional"}
          ] do
        [
          "area_rhythm",
          "#{zone.label} · #{bin.key}",
          field,
          Map.fetch!(bin, metric),
          "fotos de áreas",
          "desconocida"
        ]
      end

    hourly ++ area_rhythm ++ densities
  end

  defp metrics(section, source, data) do
    for {metric, unit} <- [
          {:crossings, "cruces de banqueta"},
          {:base, "cruces de banqueta en periodo base"},
          {:eligible, "comparación elegible"},
          {:base_coverage, "proporción de cobertura de la base"},
          {:difference, "cruces; diferencia exploratoria si no comparable"},
          {:variation, "porcentaje; exploratorio si no comparable"},
          {:covered_seconds, "segundos fuente válidos"},
          {:expected_seconds, "segundos fuente esperados"}
        ],
        Map.has_key?(data, metric) do
      [
        section,
        source,
        to_string(metric),
        if(is_nil(Map.get(data, metric)), do: "No disponible", else: Map.fetch!(data, metric)),
        unit,
        data.quality
      ]
    end
  end

  defp line(cells), do: [Enum.intersperse(Enum.map(cells, &cell/1), ","), "\r\n"]
  defp cell(value) when is_number(value), do: to_string(value)

  defp cell(value) do
    value = to_string(value)

    value =
      if Regex.match?(~r/\A\s*[=+@-]/u, value) or String.starts_with?(value, ["\t", "\r", "\n"]),
        do: "'" <> value,
        else: value

    ["\"", String.replace(value, "\"", "\"\""), "\""]
  end
end
