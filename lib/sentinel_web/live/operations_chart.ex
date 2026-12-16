defmodule SentinelWeb.OperationsChart do
  @moduledoc false
  @colors ~w(#2dd4bf #60a5fa #fbbf24 #c084fc #fb7185 #a3e635 #fb923c #22d3ee)

  def build(report), do: build(report, "cruces", "sucursales", true)

  def build_areas(report) do
    series =
      Enum.map(report.area_rhythm.series, fn row ->
        Map.merge(row, %{crossings: row.photos})
      end)

    categories =
      Enum.map(report.area_rhythm.zones, fn zone ->
        Map.merge(zone, %{
          id: zone.chart_id,
          series: Enum.map(zone.series, &Map.merge(&1, %{crossings: &1.photos}))
        })
      end)

    report
    |> Map.merge(%{series: series, branch_series: categories})
    |> build("fotos", "áreas", false)
  end

  def area_rows(report) do
    Enum.map(report.area_rhythm.series, fn row ->
      row
      |> Map.put(:id, "area-rhythm-" <> String.replace(row.key, [" ", ":"], "-"))
      |> Map.put(:crossings, row.photos)
    end)
  end

  defp build(report, measure, category, show_coverage?) do
    maximum = Enum.reduce(report.series, 0, &max(&1.crossings, &2))
    target = max(maximum / 4, 1)
    magnitude = :math.pow(10, floor(:math.log10(target)))
    step = Enum.find([1, 2, 5, 10], &(&1 * magnitude >= target)) * magnitude
    ceiling = trunc(step * 4)
    count = length(report.series)
    width = max(960, min(count * 32, 2400))

    positions =
      report.series
      |> Enum.with_index()
      |> Map.new(fn {row, i} -> {row.key, x(i, count, width)} end)

    branches =
      report.branch_series
      |> Enum.sort_by(& &1.label)
      |> Enum.map(fn branch ->
        Map.merge(branch, %{
          color: Enum.at(@colors, rem(branch.id - 1, length(@colors))),
          dash: if(rem(div(branch.id - 1, length(@colors)), 2) == 0, do: "none", else: "7 4"),
          values: Map.new(branch.series, &{&1.key, &1.crossings}),
          points: points(branch.series, positions, ceiling),
          markers:
            if(count <= 93,
              do: Enum.map(branch.series, &%{x: positions[&1.key], y: y(&1.crossings, ceiling)}),
              else: []
            ),
          total: Enum.sum(Enum.map(branch.series, & &1.crossings))
        })
      end)

    ticks =
      report.series
      |> Enum.with_index()
      |> Enum.filter(fn {_, i} -> rem(i, max(1, ceil(count / 8))) == 0 or i == count - 1 end)
      |> Enum.map(fn {row, _} -> %{label: label(row.key), x: positions[row.key]} end)

    intervals =
      report.series
      |> Enum.with_index()
      |> Enum.map(fn {row, i} ->
        details =
          Enum.map_join(
            branches,
            "; ",
            &"#{&1.label}: #{Map.get(&1.values, row.key, 0)} #{measure}"
          )

        quality = if show_coverage?, do: "; cobertura total: #{quality(row)}", else: ""

        Map.merge(row, %{
          x: positions[row.key],
          y: y(row.crossings, ceiling),
          left:
            if(count == 1,
              do: 80,
              else: positions[row.key] - (width - 120) / max(count - 1, 1) / 2
            ),
          width: if(count == 1, do: width - 120, else: (width - 120) / max(count - 1, 1)),
          detail:
            "#{Sentinel.LocalTime.display_date(String.slice(row.key, 0, 10))} #{String.slice(row.key, 11, 5)} CST · Total: #{row.crossings} #{measure}; #{details}#{quality}",
          index: i
        })
      end)

    %{
      width: width,
      ceiling: ceiling,
      branches: branches,
      ticks: ticks,
      intervals: intervals,
      y_ticks: for(i <- 0..4, do: %{value: trunc(i * step), y: y(i * step, ceiling)}),
      total_points: points(report.series, positions, ceiling),
      peak: Enum.max_by(intervals, & &1.crossings, fn -> nil end),
      axis:
        if(report.filters["granularity"] == "hour",
          do: "Fecha y hora · CST (UTC−06:00)",
          else: "Fecha · CST (UTC−06:00)"
        ),
      unit: unit(report.filters["granularity"], measure),
      category: category,
      measure: measure,
      show_coverage: show_coverage?
    }
  end

  defp quality(row),
    do:
      if(row.quality == "desconocida",
        do: "desconocida",
        else: "#{Float.round(row.coverage * 100, 1)}%"
      )

  defp unit("hour", "fotos"), do: "Fotos de áreas por hora"
  defp unit("day", "fotos"), do: "Fotos de áreas por día"
  defp unit("hour", _), do: "Cruces por hora"
  defp unit(_, _), do: "Cruces por día"

  defp x(_, 1, width), do: width / 2
  defp x(i, count, width), do: 80 + i * (width - 120) / max(count - 1, 1)
  defp y(value, ceiling), do: 280 - value * 230 / ceiling

  defp points(rows, positions, ceiling),
    do: Enum.map_join(rows, " ", &"#{positions[&1.key]},#{y(&1.crossings, ceiling)}")

  defp label(key) do
    date = String.slice(key, 8, 2) <> "/" <> String.slice(key, 5, 2)
    if byte_size(key) > 10, do: date <> " " <> String.slice(key, 11, 5), else: date
  end
end
