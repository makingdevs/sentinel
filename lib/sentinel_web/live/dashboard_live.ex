defmodule SentinelWeb.DashboardLive do
  use SentinelWeb, :live_view
  alias Sentinel.{Activity, LocalTime, Monitoring}
  alias Sentinel.Activity.Filters
  alias Sentinel.Monitoring.ProcessingSummary
  import SentinelWeb.ActivityComponents
  @keys ~w(day camera_id camera_page)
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
     |> stream(:cameras, [])
     |> stream(:crossings, [])
     |> stream(:photos, [])}
  end

  @impl true
  def handle_params(params, _, socket) do
    params = Map.take(params, @keys)
    cs = Filters.changeset(params)
    revision = socket.assigns.revision + 1
    socket = assign(socket, form: to_form(cs, as: :filters), params: params, revision: revision)

    socket =
      case Ecto.Changeset.apply_action(cs, :validate) do
        {:ok, filters} -> socket |> assign(filters: filters) |> request(:activity)
        {:error, _} -> assign(socket, filters: nil, activity_error: true)
      end

    {:noreply,
     if(connected?(socket) and is_nil(socket.assigns.operation),
       do: request(socket, :operation),
       else: socket
     )}
  end

  @impl true
  def handle_event("filter", %{"filters" => params}, socket) do
    cs = Filters.changeset(params)

    case Ecto.Changeset.apply_action(cs, :validate) do
      {:ok, filters} ->
        params = %{"day" => Date.to_iso8601(filters.day), "camera_id" => filters.camera_id}
        {:noreply, push_patch(socket, to: dashboard_path(params))}

      {:error, cs} ->
        {:noreply, assign(socket, form: to_form(cs, as: :filters))}
    end
  end

  def handle_event("retry", _, socket), do: {:noreply, request(socket, :activity)}
  def handle_event("retry-operation", _, socket), do: {:noreply, request(socket, :operation)}

  @impl true
  def handle_info({:passage_saved, _}, socket), do: {:noreply, schedule(socket, :activity)}
  def handle_info(:passages_pruned, socket), do: {:noreply, schedule(socket, :activity)}
  def handle_info({:area_capture, _, _}, socket), do: {:noreply, schedule(socket, :activity)}
  def handle_info({:visitor_status, _, _}, socket), do: {:noreply, schedule(socket, :operation)}
  def handle_info({:area_status, _, _}, socket), do: {:noreply, schedule(socket, :operation)}

  def handle_info({event, _}, socket)
      when event in [:rule_changed, :area_settings_changed, :camera_sources_changed],
      do: {:noreply, schedule(socket, :operation)}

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

    {:noreply, request(socket, :activity)}
  end

  def handle_info(:operation_poll, socket) do
    Process.send_after(self(), :operation_poll, 15_000)
    {:noreply, request(socket, :operation)}
  end

  def handle_info({:refresh, kind}, socket) do
    {:noreply, socket |> assign(timer_key(kind), nil) |> request(kind)}
  end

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
          Activity.daily_summary(f.day, camera_id: f.camera_id, camera_page: f.camera_page)
        end)
    end
  end

  defp request(socket, :operation) do
    cond do
      not connected?(socket) ->
        socket

      socket.assigns.operation_loading ->
        assign(socket, operation_pending: true)

      true ->
        socket
        |> assign(operation_loading: true, operation_pending: false)
        |> start_async(:operation, fn ->
          {Monitoring.admin_cameras() |> ProcessingSummary.from_entries(), DateTime.utc_now()}
        end)
    end
  end

  @impl true
  def handle_async({:activity, revision}, result, socket) do
    socket = assign(socket, activity_loading: false)

    socket =
      if revision == socket.assigns.revision do
        case result do
          {:ok, {:ok, data}} ->
            socket
            |> assign(
              summary: Map.drop(data, ["cameras", "crossing_samples", "area_samples"]),
              activity_error: false
            )
            |> stream(:cameras, Enum.map(data["cameras"], &Map.put(&1, :id, &1["id"])),
              reset: true
            )
            |> stream(:crossings, Enum.map(data["crossing_samples"], &Map.put(&1, :id, &1["id"])),
              reset: true
            )
            |> stream(:photos, Enum.map(data["area_samples"], &Map.put(&1, :id, &1["id"])),
              reset: true
            )

          _ ->
            assign(socket, activity_error: true)
        end
      else
        assign(socket, activity_pending: not is_nil(socket.assigns.filters))
      end

    {:noreply, if(socket.assigns.activity_pending, do: request(socket, :activity), else: socket)}
  end

  def handle_async(:operation, result, socket) do
    socket = assign(socket, operation_loading: false)

    socket =
      case result do
        {:ok, {data, at}} ->
          assign(socket, operation: data, operation_at: at, operation_error: false)

        _ ->
          assign(socket, operation_error: true)
      end

    {:noreply,
     if(socket.assigns.operation_pending, do: request(socket, :operation), else: socket)}
  end

  defp timer_key(:activity), do: :activity_timer
  defp timer_key(:operation), do: :operation_timer
  defp dashboard_path(params), do: "/dashboard?" <> URI.encode_query(params)
  defp page_path(params, page), do: dashboard_path(Map.put(params, "camera_page", page))

  defp history_path(summary, :crossings),
    do:
      "/visitors?" <>
        URI.encode_query(%{
          mode: "range",
          from: summary["day"],
          until: summary["day"],
          camera_id: if(summary["camera_known"], do: summary["camera_id"], else: "")
        })

  defp history_path(summary, :areas),
    do:
      "/area-captures?" <>
        URI.encode_query(%{
          from: summary["day"],
          until: summary["day"],
          camera_id: summary["camera_id"]
        })
end
