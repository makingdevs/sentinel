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
    params
    |> default_dates(Sentinel.LocalTime.today())
    |> select_url_params(params, socket)
  end

  defp default_dates(%{"from" => _} = params, _today), do: params
  defp default_dates(%{"until" => _} = params, _today), do: params

  defp default_dates(params, today) do
    Map.merge(params, %{
      "from" => Date.to_iso8601(Date.beginning_of_month(today)),
      "until" => Date.to_iso8601(today)
    })
  end

  defp select_url_params(params, params, socket), do: select_params(params, socket)

  defp select_url_params(params, _original, socket) do
    case connected?(socket) do
      true -> {:noreply, push_patch(socket, to: report_path(params))}
      false -> select_params(params, socket)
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

    {:noreply, select_report(cs, socket)}
  end

  defp select_report(%{valid?: true}, socket), do: request(socket)

  defp select_report(cs, socket),
    do: assign(socket, error: true, form: to_form(cs, as: :report, action: :validate))

  @impl true
  def handle_event("filter", %{"report" => attrs}, socket) do
    attrs =
      attrs
      |> Map.take(~w(from until branch_id camera_id zone_id granularity rank_by))
      |> normalize_camera_filter(socket.assigns.params)
      |> normalize_granularity()

    {:noreply, push_patch(socket, to: report_path(attrs))}
  end

  def handle_event("month", %{"offset" => offset}, socket) when offset in ~w(-1 1) do
    current = Ecto.Changeset.get_field(Filters.changeset(socket.assigns.params), :from)
    beginning = Date.beginning_of_month(current)

    target = adjacent_month(offset, beginning)
    select_month(target, Sentinel.LocalTime.today(), socket)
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
    first = period_start(period, today)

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

  defp normalize_camera_filter(attrs, previous),
    do: camera_filter(attrs, attrs["branch_id"], Map.get(previous, "branch_id", ""))

  defp camera_filter(attrs, branch, previous) when branch == previous, do: attrs
  defp camera_filter(attrs, _branch, _previous), do: Map.put(attrs, "camera_id", "")

  defp normalize_granularity(attrs) do
    case {attrs["from"], attrs["until"]} do
      {first, last} when first == last -> Map.put(attrs, "granularity", "hour")
      _ -> attrs
    end
  end

  defp adjacent_month("-1", beginning),
    do: beginning |> Date.add(-1) |> Date.beginning_of_month()

  defp adjacent_month("1", beginning), do: beginning |> Date.end_of_month() |> Date.add(1)

  defp select_month(target, today, socket) do
    case Date.compare(target, today) do
      :gt ->
        {:noreply, socket}

      _ ->
        last = Date.end_of_month(target)
        ending = month_ending(Date.compare(last, today), last, today)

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

  defp month_ending(:gt, _last, today), do: today
  defp month_ending(_order, last, _today), do: last
  defp period_start("week", today), do: Date.add(today, -6)
  defp period_start(_period, today), do: Date.beginning_of_month(today)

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

    {:noreply, retry_failed_report(socket)}
  end

  def handle_async(:report, _, socket) do
    {:noreply, socket |> assign(loading: false) |> request()}
  end

  defp retry_failed_report(%{assigns: %{pending: true, valid: true}} = socket),
    do: request(socket)

  defp retry_failed_report(socket), do: assign(socket, error: true)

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
              Date.compare(date, report.from) != :lt and Date.compare(date, report.until) != :gt
          }
          |> Map.merge(calendar_activity(activity))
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
            total + calendar_crossings(day)
          end),
        days: days
      }
    end)
  end

  defp calendar_activity(activity) when activity in [nil, false],
    do: %{crossings: 0, coverage: 0.0, quality: "desconocida"}

  defp calendar_activity(activity),
    do: %{crossings: activity.crossings, coverage: activity.coverage, quality: activity.quality}

  defp calendar_crossings(%{in_range: true, crossings: crossings}), do: crossings
  defp calendar_crossings(_day), do: 0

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
