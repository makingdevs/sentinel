defmodule SentinelWeb.OperationsLive do
  use SentinelWeb, :live_view
  alias Sentinel.OperationalReports
  alias Sentinel.OperationalReports.Filters

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       current_scope: nil,
       page_title: "Reporte operativo",
       report: nil,
       chart: nil,
       loading: false,
       valid: true,
       pending: false,
       error: false,
       stale: false,
       revision: 0,
       params: %{},
       options: %{branches: [], cameras: []},
       camera_options: [],
       heat_peak: 1
     )
     |> stream(:branches, [])
     |> stream(:cameras, [])
     |> stream(:series, [])
     |> stream(:areas, [])
     |> stream(:heatmap, [])
     |> stream(:heatmap_details, [])
     |> stream(:ranking, [])}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    revision = socket.assigns.revision + 1
    cs = Filters.changeset(params)

    socket =
      socket
      |> assign(
        valid: cs.valid?,
        revision: revision,
        params: params,
        form: to_form(cs, as: :report),
        stale: not is_nil(socket.assigns.report)
      )

    socket =
      if cs.valid?,
        do: request(socket),
        else:
          assign(socket,
            error: true,
            form: to_form(cs, as: :report, action: :validate)
          )

    {:noreply, socket}
  end

  @impl true
  def handle_event("filter", %{"report" => attrs}, socket) do
    attrs = Map.take(attrs, ~w(from until branch_id camera_id zone_id granularity rank_by))

    attrs =
      if attrs["branch_id"] != Map.get(socket.assigns.params, "branch_id", ""),
        do: Map.put(attrs, "camera_id", ""),
        else: attrs

    {:noreply, push_patch(socket, to: "/reports/operations?" <> URI.encode_query(attrs))}
  end

  def handle_event("period", %{"period" => period}, socket) when period in ~w(week month) do
    today = Sentinel.LocalTime.today()
    first = if period == "week", do: Date.add(today, -6), else: Date.beginning_of_month(today)

    attrs =
      Map.take(socket.assigns.params, ~w(branch_id camera_id zone_id rank_by))
      |> Map.merge(%{
        "from" => Date.to_iso8601(first),
        "until" => Date.to_iso8601(today),
        "granularity" => "day"
      })

    {:noreply, push_patch(socket, to: "/reports/operations?" <> URI.encode_query(attrs))}
  end

  def handle_event("retry", _, socket), do: {:noreply, request(socket)}

  defp request(%{assigns: %{valid: false}} = socket), do: socket
  defp request(%{assigns: %{loading: true}} = socket), do: assign(socket, pending: true)

  defp request(socket) do
    attrs = socket.assigns.params
    revision = socket.assigns.revision

    socket
    |> assign(loading: true, pending: false, error: false)
    |> start_async(:report, fn -> {revision, OperationalReports.report(attrs)} end)
  end

  @impl true
  def handle_async(
        :report,
        {:ok, {revision, {:ok, data}}},
        %{assigns: %{revision: revision}} = socket
      ) do
    cameras =
      data.options.cameras
      |> Enum.filter(fn c ->
        data.filters["branch_id"] == "" or to_string(c["branch_id"]) == data.filters["branch_id"]
      end)
      |> Enum.uniq_by(& &1["id"])

    chart = SentinelWeb.OperationsChart.build(data)

    series =
      Enum.map(data.series, fn row ->
        row
        |> Map.put(:id, row.key)
        |> Map.put(
          :branch_counts,
          Map.new(chart.branches, &{&1.id, Map.get(&1.values, row.key, 0)})
        )
      end)

    {:noreply,
     socket
     |> assign(
       report: data,
       chart: chart,
       options: data.options,
       camera_options: cameras,
       heat_peak: Enum.reduce(data.heatmap, 1, &max(&1.crossings, &2)),
       loading: false,
       error: false,
       stale: false
     )
     |> stream(:branches, data.branches, reset: true)
     |> stream(:cameras, data.cameras, reset: true)
     |> stream(:series, series, reset: true)
     |> stream(
       :areas,
       Enum.map(data.areas, fn a ->
         Map.put(
           a,
           :id,
           Enum.map_join(
             [a["branch_id"], a["camera_id"], a["zone_id"], a["zone_revision"]],
             ":",
             &to_string/1
           )
         )
       end),
       reset: true
     )
     |> stream(:heatmap, data.heatmap, reset: true)
     |> stream(:heatmap_details, data.heatmap, reset: true)
     |> stream(:ranking, data.ranking, reset: true)}
  end

  def handle_async(:report, {:ok, {revision, _}}, %{assigns: %{revision: revision}} = socket),
    do: {:noreply, assign(socket, loading: false, error: true)}

  def handle_async(:report, {:exit, _}, socket) do
    socket = assign(socket, loading: false)

    {:noreply,
     if(socket.assigns.pending and socket.assigns.valid,
       do: request(socket),
       else: assign(socket, error: true)
     )}
  end

  def handle_async(:report, _, socket) do
    socket = assign(socket, loading: false)
    {:noreply, if(socket.assigns.valid, do: request(socket), else: socket)}
  end

  defp export_path(data), do: "/reports/operations.csv?" <> URI.encode_query(data.filters)
  defp percent(nil), do: "No disponible"
  defp percent(n), do: "#{Float.round(n * 1.0, 1)}%"

  defp coverage(row),
    do: if(row.quality == "desconocida", do: "Desconocida", else: percent(row.coverage * 100))

  defp history_path(data, kind, camera, day \\ nil, zone \\ "") do
    params = %{
      from: if(day, do: String.slice(day, 0, 10), else: Date.to_iso8601(data.from)),
      until: if(day, do: String.slice(day, 0, 10), else: Date.to_iso8601(data.until)),
      camera_id: camera,
      operational: true,
      branch_id: data.filters["branch_id"],
      as_of: data.as_of
    }

    params =
      if day && byte_size(day) > 10,
        do: Map.put(params, :hour, String.slice(day, 11, 2)),
        else: params

    params =
      if kind == :areas,
        do: Map.put(params, :zone_id, zone),
        else: Map.put(params, :mode, "range")

    if(kind == :areas, do: "/area-captures?", else: "/visitors?") <> URI.encode_query(params)
  end

  defp heat_style(cell, peak) do
    alpha = Float.round(0.08 + 0.82 * cell.crossings / max(peak, 1), 3)

    "grid-column: #{cell.day + 1}; grid-row: #{cell.hour - 6}; background-color: rgb(45 212 191 / #{alpha})"
  end
end
