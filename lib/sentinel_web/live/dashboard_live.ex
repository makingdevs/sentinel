defmodule SentinelWeb.DashboardLive do
  use SentinelWeb, :live_view
  alias Sentinel.{Activity, LocalTime, Monitoring, OperationalReports}
  alias Sentinel.Activity.Filters
  alias Sentinel.Monitoring.ProcessingSummary
  import SentinelWeb.ActivityComponents
  @keys ~w(day branch_id camera_id)
  @topics ~w(visitor_events area_captures visitor_status visitor_rules area_capture_status area_capture_settings camera_catalog)

  @impl true
  def mount(_, _, socket) do
    if connected?(socket) do
      Enum.each(@topics, &Phoenix.PubSub.subscribe(Sentinel.PubSub, &1))
      Process.send_after(self(), :activity_poll, 30_000)
      Process.send_after(self(), :operation_poll, 15_000)
    end

    {:ok,
     socket
     |> assign(
       page_title: "Actividad global",
       current_scope: nil,
       params: %{},
       form: to_form(Filters.changeset(%{}), as: :filters),
       filters: nil,
       summary: nil,
       options: %{"branches" => [], "cameras" => []},
       rhythm: nil,
       rhythm_chart: nil,
       area_rhythm_chart: nil,
       rhythm_loading: false,
       rhythm_pending: false,
       rhythm_error: false,
       activity_stale: false,
       operation: nil,
       operation_at: nil,
       activity_error: false,
       operation_error: false,
       activity_loading: false,
       operation_loading: false,
       activity_pending: false,
       operation_pending: false,
       revision: 0,
       activity_timer: nil,
       operation_timer: nil
     )
     |> stream(:rhythm_series, [])
     |> stream(:area_rhythm_series, [])}
  end

  @impl true
  def handle_params(params, _, socket) do
    params = Map.take(params, @keys)
    cs = Filters.changeset(params)
    revision = socket.assigns.revision + 1

    socket =
      assign(socket,
        form: to_form(cs, as: :filters),
        params: params,
        revision: revision,
        activity_stale: not is_nil(socket.assigns.summary),
        operation: nil
      )

    socket =
      case Ecto.Changeset.apply_action(cs, :validate) do
        {:ok, filters} ->
          socket |> assign(filters: filters) |> request(:activity) |> request(:rhythm)

        {:error, _} ->
          assign(socket, filters: nil, activity_error: true)
      end

    {:noreply,
     if(connected?(socket) and is_nil(socket.assigns.operation),
       do: request(socket, :operation),
       else: socket
     )}
  end

  @impl true
  def handle_event("filter", %{"filters" => params}, socket) do
    params =
      if Map.get(params, "branch_id", "") != Map.get(socket.assigns.params, "branch_id", "") and
           not Enum.any?(
             socket.assigns.options["cameras"],
             &(&1["id"] == params["camera_id"] and &1["branch_id"] == params["branch_id"])
           ),
         do: Map.put(params, "camera_id", ""),
         else: params

    cs = Filters.changeset(params)

    case Ecto.Changeset.apply_action(cs, :validate) do
      {:ok, filters} ->
        params = %{
          "day" => Date.to_iso8601(filters.day),
          "camera_id" => filters.camera_id,
          "branch_id" => filters.branch_id
        }

        {:noreply, push_patch(socket, to: dashboard_path(params))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(cs, as: :filters))}
    end
  end

  def handle_event("retry", _, socket), do: {:noreply, request(socket, :activity)}
  def handle_event("retry-rhythm", _, socket), do: {:noreply, request(socket, :rhythm)}

  def handle_event("day", %{"offset" => offset}, socket) when offset in ~w(-1 1) do
    day = Date.add(socket.assigns.filters.day, String.to_integer(offset))

    if Date.compare(day, LocalTime.today()) == :gt do
      {:noreply, socket}
    else
      {:noreply,
       push_patch(socket,
         to: dashboard_path(Map.put(socket.assigns.params, "day", Date.to_iso8601(day)))
       )}
    end
  end

  def handle_event("retry-operation", _, socket), do: {:noreply, request(socket, :operation)}

  @impl true
  def handle_info({:passage_saved, _}, socket), do: {:noreply, schedule(socket, :activity)}
  def handle_info(:passages_pruned, socket), do: {:noreply, schedule(socket, :activity)}
  def handle_info({:area_capture, _, _}, socket), do: {:noreply, schedule(socket, :activity)}
  def handle_info({:visitor_status, _, _}, socket), do: {:noreply, schedule(socket, :operation)}
  def handle_info({:area_status, _, _}, socket), do: {:noreply, schedule(socket, :operation)}

  def handle_info({event, _}, socket)
      when event in [:rule_changed, :area_settings_changed, :camera_sources_changed],
      do: {:noreply, socket |> schedule(:operation) |> schedule(:activity)}

  def handle_info({:camera_changed, _}, socket),
    do: {:noreply, socket |> schedule(:operation) |> schedule(:activity)}

  def handle_info(:activity_poll, socket) do
    Process.send_after(self(), :activity_poll, 30_000)

    now = DateTime.utc_now()
    filters = Filters.rollover(socket.assigns.filters, socket.assigns.params, now)

    socket =
      if filters != socket.assigns.filters do
        assign(socket,
          filters: filters,
          revision: socket.assigns.revision + 1,
          form: to_form(Filters.changeset(socket.assigns.params, now), as: :filters)
        )
      else
        socket
      end

    {:noreply, socket |> request(:activity) |> request(:rhythm)}
  end

  def handle_info(:operation_poll, socket) do
    Process.send_after(self(), :operation_poll, 15_000)
    {:noreply, request(socket, :operation)}
  end

  def handle_info({:refresh, kind}, socket) do
    if timer = socket.assigns[timer_key(kind)], do: Process.cancel_timer(timer)

    {:noreply, socket |> assign(timer_key(kind), nil) |> request(kind) |> refresh_rhythm(kind)}
  end

  defp refresh_rhythm(socket, :activity), do: request(socket, :rhythm)
  defp refresh_rhythm(socket, _), do: socket

  defp schedule(socket, kind) do
    if is_nil(socket.assigns[timer_key(kind)]) do
      assign(socket, timer_key(kind), Process.send_after(self(), {:refresh, kind}, 1_000))
    else
      socket
    end
  end

  defp request(socket, :activity) do
    cond do
      not connected?(socket) or is_nil(socket.assigns.filters) ->
        socket

      socket.assigns.activity_loading ->
        assign(socket, activity_pending: true)

      true ->
        f = socket.assigns.filters
        revision = socket.assigns.revision

        socket
        |> assign(activity_loading: true, activity_pending: false)
        |> start_async({:activity, revision}, fn ->
          Activity.daily_summary(f.day,
            camera_id: f.camera_id,
            branch_id: f.branch_id,
            projection: :dashboard
          )
        end)
    end
  end

  defp request(socket, :rhythm) do
    cond do
      not connected?(socket) or is_nil(socket.assigns.filters) ->
        socket

      socket.assigns.rhythm_loading ->
        assign(socket, rhythm_pending: true)

      true ->
        f = socket.assigns.filters
        revision = socket.assigns.revision

        attrs = %{
          "from" => Date.to_iso8601(f.day),
          "until" => Date.to_iso8601(f.day),
          "branch_id" => f.branch_id,
          "camera_id" => f.camera_id,
          "granularity" => "hour"
        }

        socket
        |> assign(rhythm_loading: true, rhythm_pending: false)
        |> start_async({:rhythm, revision}, fn -> OperationalReports.report(attrs) end)
    end
  end

  defp request(socket, :operation) do
    cond do
      not connected?(socket) ->
        socket

      socket.assigns.operation_loading ->
        assign(socket, operation_pending: true)

      true ->
        branch_id = if socket.assigns.filters, do: socket.assigns.filters.branch_id, else: ""
        revision = socket.assigns.revision

        socket
        |> assign(operation_loading: true, operation_pending: false)
        |> start_async({:operation, revision}, fn ->
          branch =
            Sentinel.OperationalReports.Catalog.options().branches
            |> Enum.find_value(fn {name, id} -> if to_string(id) == branch_id, do: name end)

          entries =
            Monitoring.admin_cameras()
            |> Enum.filter(&(branch_id == "" or &1.camera.branch == branch))

          {ProcessingSummary.from_entries(entries), DateTime.utc_now()}
        end)
    end
  end

  @impl true
  def handle_async({:activity, revision}, result, socket) do
    socket = socket |> assign(activity_loading: false) |> accept_activity(revision, result)
    {:noreply, continue_pending(socket, :activity)}
  end

  def handle_async({:rhythm, revision}, result, socket) do
    socket = socket |> assign(rhythm_loading: false) |> accept_rhythm(revision, result)
    {:noreply, continue_pending(socket, :rhythm)}
  end

  def handle_async({:operation, revision}, result, socket) do
    socket = socket |> assign(operation_loading: false) |> accept_operation(revision, result)
    {:noreply, continue_pending(socket, :operation)}
  end

  defp accept_activity(%{assigns: %{revision: revision}} = socket, revision, {:ok, {:ok, data}}) do
    socket
    |> assign(
      summary: Map.drop(data, ["cameras", "crossing_samples", "area_samples"]),
      activity_error: false,
      activity_stale: false,
      options: data["options"]
    )
  end

  defp accept_activity(%{assigns: %{revision: revision}} = socket, revision, _result),
    do: assign(socket, activity_error: true)

  defp accept_activity(socket, _revision, _result),
    do: assign(socket, activity_pending: not is_nil(socket.assigns.filters))

  defp accept_rhythm(%{assigns: %{revision: revision}} = socket, revision, {:ok, {:ok, data}}) do
    area_rhythm_chart = SentinelWeb.OperationsChart.build_areas(data)

    socket
    |> assign(
      rhythm: data,
      rhythm_chart: SentinelWeb.OperationsChart.build(data),
      area_rhythm_chart: area_rhythm_chart,
      rhythm_error: false
    )
    |> stream(
      :rhythm_series,
      Enum.map(data.series, &Map.put(&1, :id, "rhythm-" <> &1.key)),
      reset: true
    )
    |> stream(
      :area_rhythm_series,
      SentinelWeb.OperationsChart.area_rows(data),
      reset: true
    )
  end

  defp accept_rhythm(%{assigns: %{revision: revision}} = socket, revision, _result),
    do: assign(socket, rhythm_error: true)

  defp accept_rhythm(socket, _revision, _result),
    do: assign(socket, rhythm_pending: not is_nil(socket.assigns.filters))

  defp accept_operation(%{assigns: %{revision: revision}} = socket, revision, {:ok, {data, at}}),
    do: assign(socket, operation: data, operation_at: at, operation_error: false)

  defp accept_operation(%{assigns: %{revision: revision}} = socket, revision, _result),
    do: assign(socket, operation_error: true)

  defp accept_operation(socket, _revision, _result), do: assign(socket, operation_pending: true)

  defp continue_pending(%{assigns: %{activity_pending: true}} = socket, :activity),
    do: request(socket, :activity)

  defp continue_pending(%{assigns: %{rhythm_pending: true}} = socket, :rhythm),
    do: request(socket, :rhythm)

  defp continue_pending(%{assigns: %{operation_pending: true}} = socket, :operation),
    do: request(socket, :operation)

  defp continue_pending(socket, _kind), do: socket

  defp timer_key(:activity), do: :activity_timer
  defp timer_key(:operation), do: :operation_timer
  defp dashboard_path(params), do: "/dashboard?" <> URI.encode_query(params)

  defp history_path(summary, kind) do
    params = %{
      from: summary["day"],
      until: summary["day"],
      camera_id: summary["camera_id"],
      scope: "activity",
      branch_id: summary["branch_id"],
      as_of: summary["as_of"]
    }

    params = if kind == :crossings, do: Map.put(params, :mode, "range"), else: params
    if(kind == :crossings, do: "/visitors?", else: "/area-captures?") <> URI.encode_query(params)
  end
end
