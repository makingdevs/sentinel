defmodule SentinelWeb.ReportComponents do
  @moduledoc "Shared report presentation with bounded series and no queries."
  use SentinelWeb, :html

  attr :id, :string, required: true
  attr :report, :map, required: true
  attr :chart, :map, required: true
  attr :rows, :any, required: true
  attr :title, :string, default: "Ritmo de la banqueta"
  attr :description, :string, default: nil
  attr :measure, :string, default: "cruces"
  attr :category, :string, default: "sucursales"
  attr :kind, :atom, default: :crossings
  attr :show_coverage, :boolean, default: true
  attr :empty_message, :string, default: "No hay intervalos para mostrar en este periodo."

  def rhythm(assigns) do
    ~H"""
    <section
      id={@id <> "-timeline"}
      class="min-w-0 rounded-2xl border border-white/10 bg-slate-900/50 p-5 sm:p-6"
    >
      <div class="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h2 class="text-lg font-semibold">{@title}</h2>
          <p class="mt-2 max-w-3xl text-sm text-slate-400">
            {if @description,
              do: @description,
              else:
                "Cruces registrados por sucursal, en ambas direcciones. Cada punto corresponde a un intervalo del periodo seleccionado."}
          </p>
        </div>
        <nav
          :if={@id == "operations" and @kind == :crossings}
          id={@id <> "-chart-granularity"}
          aria-label="Detalle temporal de la gráfica"
          class="flex rounded-lg border border-white/10 bg-slate-950/60 p-1"
        >
          <.link
            :for={{value, label} <- [{"day", "Por día"}, {"hour", "Por hora"}]}
            id={@id <> "-chart-#{value}"}
            patch={"/reports/operations?" <> URI.encode_query(Map.put(@report.filters, "granularity", value))}
            aria-current={if(@report.filters["granularity"] == value, do: "true", else: "false")}
            class={[
              "rounded-md px-3 py-2 text-xs font-medium transition",
              if(@report.filters["granularity"] == value,
                do: "bg-teal-400/15 text-teal-200",
                else: "text-slate-400 hover:bg-white/5 hover:text-white"
              )
            ]}
          >{label}</.link>
        </nav>
      </div>
      <div
        id={@id <> "-chart-legend"}
        class="mt-5 flex flex-wrap items-center gap-x-5 gap-y-3 text-xs"
      >
        <div
          :for={branch <- @chart.branches}
          id={@id <> "-chart-legend-#{branch.id}"}
          class="flex items-center gap-2"
        >
          <span
            class="h-2.5 w-2.5 rounded-full"
            style={"background-color: #{branch.color}"}
            aria-hidden="true"
          ></span>
          <span class="text-slate-300">{branch.label}</span>
          <span class="font-semibold tabular-nums text-white">{branch.total} {measure_label(
            branch.total,
            @measure
          )}</span>
        </div>
        <span class="flex items-center gap-2 text-slate-400"><span
          class="w-5 border-t-2 border-dashed border-slate-300"
          aria-hidden="true"
        ></span>Total de {@category}</span>
      </div>
      <div
        :if={@chart.peak}
        id={@id <> "-chart-peak"}
        class="mt-5 flex flex-wrap items-center gap-x-5 gap-y-2 rounded-lg border border-white/5 bg-white/[0.025] px-4 py-3 text-xs text-slate-400"
      >
        <span>Mayor registro {if(@report.filters["granularity"] == "hour",
          do: "por hora",
          else: "por día"
        )}: <strong class="font-medium text-slate-100">{interval_label(@chart.peak.key)} CST</strong></span>
        <span class="font-semibold tabular-nums text-teal-200">{@chart.peak.crossings} {measure_label(
          @chart.peak.crossings,
          @measure
        )} en total</span>
        <span :if={@show_coverage}>Cobertura del intervalo: {coverage(@chart.peak)}</span>
      </div>
      <p
        :if={@chart.intervals == []}
        id={@id <> "-chart-empty"}
        class="mt-5 rounded-lg bg-white/[0.025] p-4 text-sm text-slate-400"
      >
        {@empty_message}
      </p>
      <div
        :if={@chart.intervals != []}
        class="mt-5 overflow-x-auto rounded-xl border border-white/5 bg-slate-950/40"
      >
        <svg
          id={@id <> "-chart"}
          viewBox={"0 0 #{@chart.width} 350"}
          style={"min-width: #{max(760, @chart.width)}px"}
          class="h-auto w-full"
          role="img"
          aria-labelledby={@id <> "-chart-title " <> @id <> "-chart-desc"}
        >
          <title id={@id <> "-chart-title"}>{@title} por {@category} e intervalo</title>
          <desc id={@id <> "-chart-desc"}>
            Eje vertical: {@chart.unit}. Eje horizontal: {@chart.axis}. Una línea de color por {@category} y una línea discontinua para el total. Los valores están disponibles por intervalo y en la tabla.{if @show_coverage,
              do: " La cobertura también aparece por intervalo.",
              else: " Solo cuenta fotos conservadas; no representa ocupación."}
          </desc>
          <text id={@id <> "-chart-y-label"} x="80" y="24" fill="#cbd5e1" font-size="12">
            {@chart.unit}
          </text>
          <g :for={tick <- @chart.y_ticks}>
            <line
              x1="80"
              x2={@chart.width - 40}
              y1={tick.y}
              y2={tick.y}
              stroke="#334155"
              stroke-opacity="0.5"
              stroke-dasharray="3 5"
            />
            <text x="65" y={tick.y + 4} text-anchor="end" fill="#94a3b8" font-size="11">
              {tick.value}
            </text>
          </g>
          <line x1="80" x2="80" y1="50" y2="280" stroke="#475569" />
          <line x1="80" x2={@chart.width - 40} y1="280" y2="280" stroke="#475569" />
          <g :for={tick <- @chart.ticks}>
            <line x1={tick.x} x2={tick.x} y1="280" y2="286" stroke="#475569" />
            <text x={tick.x} y="305" text-anchor="middle" fill="#94a3b8" font-size="11">
              {tick.label}
            </text>
          </g>
          <text
            id={@id <> "-chart-x-label"}
            x={@chart.width / 2}
            y="335"
            text-anchor="middle"
            fill="#cbd5e1"
            font-size="12"
          >
            {@chart.axis}
          </text>
          <polyline
            points={@chart.total_points}
            fill="none"
            stroke="#cbd5e1"
            stroke-opacity="0.65"
            stroke-dasharray="6 5"
            stroke-width="2"
            vector-effect="non-scaling-stroke"
          />
          <g :for={branch <- @chart.branches} id={@id <> "-chart-branch-#{branch.id}"}>
            <title>{branch.label}: {branch.total} {@measure} en el periodo</title>
            <polyline
              points={branch.points}
              fill="none"
              stroke={branch.color}
              stroke-dasharray={branch.dash}
              stroke-width="2.5"
              stroke-linejoin="round"
              stroke-linecap="round"
              vector-effect="non-scaling-stroke"
            />
            <circle
              :for={point <- branch.markers}
              cx={point.x}
              cy={point.y}
              r="3"
              fill={branch.color}
            />
          </g>
          <g
            :for={row <- @chart.intervals}
            id={@id <> "-chart-interval-#{row.index}"}
            class="group"
            tabindex="0"
            aria-label={row.detail}
          >
            <title>{row.detail}</title>
            <rect
              x={max(80, row.left)}
              y="45"
              width={min(row.width, @chart.width - 40 - max(80, row.left))}
              height="240"
              fill="transparent"
              class="transition hover:fill-white/5"
            />
            <line
              x1={row.x}
              x2={row.x}
              y1="45"
              y2="280"
              stroke="#e2e8f0"
              stroke-opacity="0.4"
              class="opacity-0 group-hover:opacity-100 group-focus:opacity-100"
            />
            <circle
              cx={row.x}
              cy={row.y}
              r={if(length(@chart.intervals) <= 31, do: 3, else: 0)}
              fill="#cbd5e1"
            />
          </g>
          <circle
            :if={length(@chart.intervals) == 1}
            id={@id <> "-single-point"}
            cx={@chart.width / 2}
            cy={@chart.peak.y}
            r="5"
            fill="#2dd4bf"
          />
        </svg>
      </div>
      <p id={@id <> "-chart-help"} class="mt-3 text-xs leading-relaxed text-slate-500">
        {if @show_coverage,
          do:
            "Pasa el cursor sobre un intervalo para ver sus conteos por sucursal y cobertura. En móvil, desliza la gráfica o abre la tabla. Solo se muestran intervalos de 08:00 a 21:00 CST; los horarios nocturnos se omiten. Cobertura desconocida no confirma cero actividad.",
          else:
            "Pasa el cursor sobre un intervalo para ver sus fotos por área. En móvil, desliza la gráfica o abre la tabla. Solo se cuentan imágenes iniciales y adicionales conservadas entre 08:00 y 21:00 CST; su ausencia no confirma que el área estuviera inactiva."}
      </p>
      <details class="mt-4">
        <summary class="cursor-pointer text-sm text-teal-200">
          Ver tabla de intervalos y {@measure}
        </summary>
        <div class="mt-4 max-h-96 overflow-auto">
          <table id={@id <> "-series-table"} class="w-full text-left text-sm tabular-nums">
            <caption class="sr-only">{@title} por intervalo CST</caption>
            <thead class="text-slate-400">
              <tr>
                <th class="p-3">Intervalo CST</th>
                <th
                  :for={branch <- @chart.branches}
                  class="p-3 text-right"
                  style={"color: #{branch.color}"}
                >
                  {branch.label}
                </th>
                <th class="p-3 text-right">Total de {@measure}</th><th
                  :if={@show_coverage}
                  class="p-3"
                >
                  Cobertura total
                </th><th>
                  Historial del día
                </th>
              </tr>
            </thead>
            <tbody id={@id <> "-series"} phx-update="stream">
              <tr :for={{id, row} <- @rows} id={id} class="border-t border-white/5">
                <th scope="row" class="p-3 font-normal">{interval_label(row.key)}</th>
                <td :for={branch <- @chart.branches} class="p-3 text-right">
                  {Map.get(branch.values, row.key, 0)}
                </td>
                <td class="p-3 text-right font-semibold">{row.crossings}</td><td
                  :if={@show_coverage}
                  class="p-3"
                >
                  {coverage(row)}
                </td><td>
                  <.link
                    navigate={
                      history_path(
                        @report,
                        @kind,
                        @report.filters["camera_id"],
                        row.key,
                        @report.filters["zone_id"]
                      )
                    }
                    class="text-teal-200 underline"
                  >{if @kind == :areas, do: "Ver capturas", else: "Ver registros"}</.link>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </details>
    </section>
    """
  end

  def interval_label(key) do
    label = key |> String.slice(0, 10) |> Sentinel.LocalTime.display_date()
    if byte_size(key) > 10, do: label <> " · " <> String.slice(key, 11, 5), else: label
  end

  defp coverage(row),
    do: if(row.quality == "desconocida", do: "Desconocida", else: percent(row.coverage * 100))

  defp percent(n), do: "#{Float.round(n * 1.0, 1)}%"

  def history_path(data, kind, camera, day \\ nil, zone \\ "") do
    params =
      data
      |> history_dates(day)
      |> Map.merge(%{
        camera_id: camera,
        operational: true,
        branch_id: data.filters["branch_id"],
        as_of: data.as_of
      })
      |> history_hour(day)
      |> history_kind(kind, zone)

    history_base(kind) <> URI.encode_query(params)
  end

  defp history_dates(data, day) when day in [nil, false],
    do: %{from: Date.to_iso8601(data.from), until: Date.to_iso8601(data.until)}

  defp history_dates(_data, day),
    do: %{from: String.slice(day, 0, 10), until: String.slice(day, 0, 10)}

  defp history_hour(params, day) when is_binary(day) and byte_size(day) > 10,
    do: Map.put(params, :hour, String.slice(day, 11, 2))

  defp history_hour(params, _day), do: params
  defp history_kind(params, :areas, zone), do: Map.put(params, :zone_id, zone)
  defp history_kind(params, _kind, _zone), do: Map.put(params, :mode, "range")
  defp history_base(:areas), do: "/area-captures?"
  defp history_base(_kind), do: "/visitors?"

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :bins, :list, required: true
  attr :report, :map, required: true
  attr :kind, :atom, required: true

  def density(assigns) do
    assigns = assign(assigns, :maximum, Enum.reduce(assigns.bins, 1, &max(&1["count"], &2)))

    ~H"""
    <section
      id={@id}
      class="min-w-0 rounded-2xl border border-white/10 bg-slate-900/60 p-5 sm:p-6"
    >
      <h2 class="text-lg font-semibold">{@title}</h2>
      <p class="mt-2 text-xs leading-6 text-slate-400">
        Imágenes conservadas por intervalo · 08:00–21:00 CST. Selecciona un intervalo para abrir su evidencia. Sin imágenes no implica ausencia de cruces.
      </p>
      <div class="mt-5 flex h-32 items-end gap-px" aria-label={@title}>
        <.link
          :for={bin <- @bins}
          id={@id <> "-bin-#{bin["bin"]}"}
          navigate={density_path(@report, @kind, bin)}
          title={density_label(bin)}
          aria-label={density_label(bin)}
          class={[
            "group flex h-full min-w-0 flex-1 items-end rounded-sm transition hover:bg-teal-300/20 focus-visible:outline-2 focus-visible:outline-teal-200",
            if(bin["in_scope"], do: "bg-white/[0.025]", else: "bg-slate-700/15")
          ]}
        >
          <span
            class="block w-full rounded-t-sm bg-teal-400 transition group-hover:bg-teal-200"
            style={"height: #{max(2, bin["count"] * 100 / @maximum)}%; opacity: #{if bin["count"] == 0, do: 0.12, else: 0.85}"}
          ></span>
        </.link>
      </div>
      <p
        :if={Enum.all?(@bins, &(&1["count"] == 0))}
        id={@id <> "-empty"}
        class="mt-3 text-sm text-slate-400"
      >
        Sin evidencia visual disponible en la selección.
      </p>
      <details class="mt-4 text-xs text-slate-300">
        <summary class="cursor-pointer text-teal-200">Ver intervalos y cámaras</summary>
        <div class="mt-3 max-h-80 overflow-auto">
          <table id={@id <> "-table"} class="w-full text-left">
            <caption class="sr-only">Imágenes por intervalo CST</caption>
            <thead>
              <tr>
                <th>Intervalo</th><th>Imágenes</th><th>Cámaras</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={bin <- @bins} class="border-t border-white/5">
                <th class="py-2 font-normal">
                  <.link navigate={density_path(@report, @kind, bin)} class="text-teal-200 underline">{density_label(
                    bin
                  )}</.link>
                </th>
                <td>{bin["count"]}</td><td>
                  {Enum.map_join(bin["cameras"], " · ", &"#{&1["camera_id"]}: #{&1["count"]}")}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </details>
      <p class="mt-3 text-xs text-slate-500">
        Fuera del horario operativo: fuera de alcance. Cero imágenes no certifica cobertura; el corte puede dejar un intervalo parcial.
      </p>
    </section>
    """
  end

  defp density_label(bin),
    do:
      "#{SentinelWeb.ActivityComponents.format_time(bin["from_at"])} a #{SentinelWeb.ActivityComponents.format_time(bin["until_at"])} CST · #{bin["count"]} imágenes#{if not bin["in_scope"], do: " · fuera de alcance", else: ""}#{if bin["partial"], do: " · corte parcial", else: ""}"

  defp density_path(report, kind, bin) do
    base = history_path(report, kind, report.filters["camera_id"], nil, report.filters["zone_id"])

    {path, query} =
      case String.split(base, "?", parts: 2) do
        [path, query] -> {path, URI.decode_query(query)}
      end

    query =
      Map.merge(query, %{
        "scope" => if(kind == :crossings, do: "images", else: "operational"),
        "interval_from" => bin["from_at"] <> "Z",
        "interval_until" => bin["until_at"] <> "Z"
      })

    path <> "?" <> URI.encode_query(query)
  end

  attr :id, :string, required: true
  attr :report, :map, required: true
  attr :months, :any, required: true
  attr :peak, :integer, required: true

  def monthly_activity(assigns) do
    ~H"""
    <section
      id={@id}
      class="min-w-0 rounded-2xl border border-white/10 bg-slate-900/60 p-5 sm:p-6"
      aria-labelledby={@id <> "-title"}
    >
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 id={@id <> "-title"} class="text-lg font-semibold">Actividad mensual</h2>
          <p class="mt-2 text-sm text-slate-400">
            Cruces diarios registrados · CST · selecciona un día para abrir su detalle por hora.
          </p>
        </div>
        <p class="text-xs text-slate-400">
          El color representa cruces; la cobertura se indica en cada día.
        </p>
      </div>
      <div id={@id <> "-months"} phx-update="stream" class="mt-5 grid gap-6 xl:grid-cols-2">
        <article :for={{id, month} <- @months} id={id} class="min-w-0">
          <h3 class="flex items-center justify-between text-sm font-semibold capitalize">
            <span>{month.label}</span>
            <span class="font-normal text-slate-400">{month.crossings} cruces en el periodo</span>
          </h3>
          <div class="mt-3 grid grid-cols-7 gap-1 text-center text-[11px]">
            <span :for={weekday <- ~w(L M X J V S D)} class="py-1 text-slate-500">{weekday}</span>
            <span
              :for={offset <- if(month.offset > 0, do: 1..month.offset, else: [])}
              id={@id <> "-#{month.id}-blank-#{offset}"}
              aria-hidden="true"
            ></span>
            <span :for={day <- month.days}>
              <.link
                :if={day.in_range}
                patch={monthly_day_path(@report, day.date)}
                id={@id <> "-day-#{day.id}"}
                title={monthly_day_label(day)}
                aria-label={monthly_day_label(day)}
                data-quality={day.quality}
                class={[
                  "flex aspect-square flex-col items-center justify-center rounded-md border border-white/5 transition hover:ring-1 hover:ring-teal-100 focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-teal-100",
                  if(day.crossings == 0,
                    do: "bg-white/[0.035] text-slate-400",
                    else: "bg-teal-400/20 text-teal-50 hover:bg-teal-300/40"
                  )
                ]}
                style={"background-color: rgb(45 212 191 / #{min(90, 12 + day.crossings * 78 / @peak)}%)"}
              >
                <span>{day.date.day}</span>
                <span class="text-[9px] tabular-nums">{day.crossings}</span>
                <span class="sr-only">{coverage_mark(day.quality)}</span>
              </.link>
              <span
                :if={!day.in_range}
                class="flex aspect-square flex-col items-center justify-center rounded-md bg-slate-950/20 text-slate-600"
                aria-hidden="true"
              >{day.date.day}</span>
            </span>
          </div>
        </article>
      </div>
      <p class="mt-4 text-xs leading-relaxed text-slate-500">
        Un día sin color puede tener cobertura desconocida y no confirma ausencia de actividad. Los días fuera del rango están atenuados.
      </p>
    </section>
    """
  end

  defp monthly_day_label(day) do
    coverage =
      if day.quality == "desconocida", do: "desconocida", else: percent(day.coverage * 100)

    "#{Sentinel.LocalTime.display_date(day.date)} · #{day.crossings} cruces · cobertura #{coverage}"
  end

  defp coverage_mark("desconocida"), do: "Cobertura desconocida"
  defp coverage_mark("parcial"), do: "Cobertura parcial"
  defp coverage_mark(_), do: "Cobertura completa"

  defp monthly_day_path(report, date) do
    params =
      report.filters
      |> Map.put("from", Date.to_iso8601(date))
      |> Map.put("until", Date.to_iso8601(date))
      |> Map.put("granularity", "hour")

    "/reports/operations?" <> URI.encode_query(params)
  end

  defp measure_label(1, "fotos"), do: "foto"
  defp measure_label(1, "cruces"), do: "cruce"
  defp measure_label(_count, measure), do: measure
end
