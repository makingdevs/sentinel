defmodule SentinelWeb.OperationsLive do
  use SentinelWeb, :live_view
  alias Sentinel.OperationalReports
  import SentinelWeb.ReportComponents, only: [history_path: 3, history_path: 5]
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
       area_chart: nil,
       loading: false,
       valid: true,
       pending: false,
       error: false,
       stale: false,
       revision: 0,
       params: %{},
       options: %{branches: [], cameras: []},
       camera_options: [],
       heat_peak: 1,
       monthly_activity_peak: 1
     )
     |> stream(:branches, [])
     |> stream(:cameras, [])
     |> stream(:series, [])
     |> stream(:area_rhythm_series, [])
     |> stream(:areas, [])
     |> stream(:heatmap, [])
     |> stream(:heatmap_details, [])
     |> stream(:ranking, [])}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    original_params = params
    today = Sentinel.LocalTime.today()

    params =
      if not Map.has_key?(params, "from") and not Map.has_key?(params, "until"),
        do:
          Map.merge(params, %{
            "from" => Date.to_iso8601(Date.beginning_of_month(today)),
            "until" => Date.to_iso8601(today)
          }),
        else: params

    if original_params != params and connected?(socket) do
      {:noreply, push_patch(socket, to: report_path(params))}
    else
      select_params(params, socket)
    end
  end

  defp select_params(params, socket) do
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

    attrs =
      if attrs["from"] == attrs["until"], do: Map.put(attrs, "granularity", "hour"), else: attrs

    {:noreply, push_patch(socket, to: report_path(attrs))}
  end

  def handle_event("month", %{"offset" => offset}, socket) when offset in ~w(-1 1) do
    current = Ecto.Changeset.get_field(Filters.changeset(socket.assigns.params), :from)
    beginning = Date.beginning_of_month(current)

    target =
      if offset == "-1",
        do: beginning |> Date.add(-1) |> Date.beginning_of_month(),
        else: beginning |> Date.end_of_month() |> Date.add(1)

    today = Sentinel.LocalTime.today()

    if Date.compare(target, today) == :gt do
      {:noreply, socket}
    else
      ending =
        if Date.compare(Date.end_of_month(target), today) == :gt,
          do: today,
          else: Date.end_of_month(target)

      attrs =
        socket.assigns.params
        |> Map.take(~w(branch_id camera_id zone_id rank_by))
        |> Map.merge(%{
          "from" => Date.to_iso8601(target),
          "until" => Date.to_iso8601(ending),
          "granularity" => "day"
        })

      {:noreply, push_patch(socket, to: report_path(attrs))}
    end
  end

  def handle_event("day", %{"day" => day}, socket) do
    attrs =
      socket.assigns.params
      |> Map.take(~w(branch_id camera_id zone_id rank_by))
      |> Map.merge(%{"from" => day, "until" => day, "granularity" => "hour"})

    {:noreply, push_patch(socket, to: report_path(attrs))}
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
    area_chart = SentinelWeb.OperationsChart.build_areas(data)
    area_rhythm_rows = SentinelWeb.OperationsChart.area_rows(data)
    monthly_activity = calendar_months(data)
    monthly_activity_peak = Enum.reduce(data.daily_activity, 1, &max(&1.crossings, &2))

    data =
      Map.put(
        data,
        :hourly_analysis,
        Enum.map(
          data.hourly_analysis,
          &Map.merge(&1, %{"entries" => &1["crossings"], "exits" => 0})
        )
      )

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
       area_chart: area_chart,
       options: data.options,
       camera_options: cameras,
       heat_peak: Enum.reduce(data.heatmap, 1, &max(&1.crossings, &2)),
       monthly_activity_peak: monthly_activity_peak,
       loading: false,
       error: false,
       stale: false
     )
     |> stream(:branches, data.branches, reset: true)
     |> stream(:cameras, data.cameras, reset: true)
     |> stream(:series, series, reset: true)
     |> stream(:area_rhythm_series, area_rhythm_rows, reset: true)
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
     |> stream(:monthly_activity, monthly_activity, reset: true)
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

  defp report_path(params), do: "/reports/operations?" <> URI.encode_query(params)

  defp calendar_months(report) do
    first_month = Date.beginning_of_month(report.from)
    last_month = Date.beginning_of_month(report.until)
    daily = Map.new(report.daily_activity, &{Date.from_iso8601!(&1.key), &1})

    Stream.iterate(first_month, &Date.add(&1, 1))
    |> Stream.take_while(&(Date.compare(&1, last_month) != :gt))
    |> Enum.map(fn first ->
      last = Date.end_of_month(first)

      days =
        Enum.map(Date.range(first, last), fn date ->
          activity = Map.get(daily, date)

          %{
            id: Date.to_iso8601(date),
            date: date,
            in_range:
              Date.compare(date, report.from) != :lt and Date.compare(date, report.until) != :gt,
            crossings: if(activity, do: activity.crossings, else: 0),
            coverage: if(activity, do: activity.coverage, else: 0.0),
            quality: if(activity, do: activity.quality, else: "desconocida")
          }
        end)

      label =
        first
        |> Sentinel.LocalTime.display_date()
        |> String.split()
        |> Enum.drop(2)
        |> Enum.join(" ")

      %{
        id: "operations-month-#{String.slice(Date.to_iso8601(first), 0, 7)}",
        label: label,
        offset: Date.day_of_week(first) - 1,
        crossings:
          Enum.reduce(days, 0, fn day, total ->
            total + if(day.in_range, do: day.crossings, else: 0)
          end),
        days: days
      }
    end)
  end

  defp export_path(data), do: "/reports/operations.csv?" <> URI.encode_query(data.filters)
  defp percent(nil), do: "No disponible"
  defp percent(n), do: "#{Float.round(n * 1.0, 1)}%"

  defp coverage(row),
    do: if(row.quality == "desconocida", do: "Desconocida", else: percent(row.coverage * 100))

  defp heat_style(cell, peak) do
    alpha = Float.round(0.08 + 0.82 * cell.crossings / max(peak, 1), 3)

    "grid-column: #{cell.day + 1}; grid-row: #{cell.hour - 6}; background-color: rgb(45 212 191 / #{alpha})"
  end
end
