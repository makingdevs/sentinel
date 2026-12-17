defmodule SentinelWeb.AreaCapturesLive do
  use SentinelWeb, :live_view
  alias Sentinel.{AreaCaptures, LocalTime, Monitoring}
  alias Sentinel.AreaCaptures.{Filters, Timeline}

  @keys ~w(camera_id zone_id from until scope interval_from interval_until operational branch_id as_of hour)

  @impl true
  def mount(_, _, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Sentinel.PubSub, "area_captures")
    cs = Filters.changeset(%{})

    {:ok,
     socket
     |> assign(
       page_title: "Capturas por área",
       current_scope: nil,
       form: to_form(cs, as: :filters),
       filters: Ecto.Changeset.apply_changes(cs),
       params: %{},
       filters_valid?: true,
       page: 1,
       total: 0,
       activity_total: 0,
       bin_count: 0,
       peak: 1,
       interval_seconds: 300,
       ticks: [],
       legend: [],
       camera_colors: %{},
       selection: nil,
       selection_notice?: false,
       episode: nil,
       selected_id: nil,
       camera_options: [{"Todas las cámaras", ""}],
       zone_options: [{"Todas las áreas", ""}],
       camera_names: %{},
       loading?: false,
       query_error?: false,
       refresh_timer: nil,
       refresh_pending?: false,
       now: DateTime.utc_now()
     )
     |> stream(:episodes, [])
     |> stream_configure(:timeline_bins, dom_id: &"area-bin-#{&1.id}")
     |> stream(:timeline_bins, [])}
  end

  @impl true
  def handle_params(params, _, socket) do
    cs = Filters.changeset(Map.take(params, @keys))

    case Ecto.Changeset.apply_action(cs, :validate) do
      {:ok, filters} ->
        {selection, notice?} =
          Timeline.selection(Filters.query(filters), params["bin"]) |> selected_interval()

        url_params = params |> Map.take(@keys) |> selection_params(selection)

        socket =
          assign(socket,
            filters: filters,
            filters_valid?: true,
            form: to_form(cs, as: :filters),
            params: url_params,
            selection: selection,
            selection_notice?: notice?,
            page: page(params["page"]),
            selected_id: params["id"],
            episode: nil
          )

        {:noreply, refresh_connected(socket)}

      {:error, cs} ->
        {:noreply,
         socket
         |> cancel_async(:history)
         |> assign(
           form: to_form(cs, as: :filters),
           filters_valid?: false,
           episode: nil,
           selected_id: nil,
           total: 0,
           activity_total: 0,
           bin_count: 0,
           legend: [],
           ticks: [],
           selection: nil,
           selection_notice?: false,
           loading?: false
         )
         |> stream(:episodes, [], reset: true)
         |> stream(:timeline_bins, [], reset: true)}
    end
  end

  @impl true
  def handle_event("filter", %{"filters" => attrs}, socket) do
    attrs =
      Map.merge(
        Map.take(
          socket.assigns.params,
          ~w(scope interval_from interval_until operational branch_id as_of hour)
        ),
        attrs
      )

    cs = Filters.changeset(attrs)

    case Ecto.Changeset.apply_action(cs, :validate) do
      {:ok, filters} ->
        params = Filters.params(filters)

        {:noreply, push_patch(socket, to: history_path(params))}

      {:error, cs} ->
        {:noreply, assign(socket, :form, to_form(cs, as: :filters))}
    end
  end

  def handle_event("select-area-bin", _, %{assigns: %{loading?: true}} = socket),
    do: {:noreply, socket}

  def handle_event("select-area-bin", %{"id" => id}, socket) do
    case Timeline.selection(Filters.query(socket.assigns.filters), id) do
      {:ok, %{id: bin}} ->
        params = Map.put(socket.assigns.params, "bin", to_string(bin))
        {:noreply, push_patch(socket, to: history_path(params))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("reset-area-selection", _, socket),
    do: {:noreply, push_patch(socket, to: history_path(Map.delete(socket.assigns.params, "bin")))}

  def handle_event("retry", _, socket), do: {:noreply, refresh(socket)}

  @impl true
  def handle_info({:area_capture, :failed, _}, socket),
    do:
      {:noreply,
       socket
       |> put_flash(
         :error,
         "No se pudo guardar una captura. Revisa el almacenamiento y las métricas de capturas."
       )
       |> schedule_refresh()}

  def handle_info({:area_capture, _, _}, socket), do: {:noreply, schedule_refresh(socket)}

  def handle_info(:refresh, socket) do
    socket = assign(socket, :refresh_timer, nil)

    {:noreply, refresh_or_defer(socket)}
  end

  defp refresh_or_defer(%{assigns: %{loading?: true}} = socket),
    do: assign(socket, :refresh_pending?, true)

  defp refresh_or_defer(socket), do: refresh(socket)

  defp refresh_connected(socket) do
    case connected?(socket) do
      true -> refresh(socket)
      false -> socket
    end
  end

  defp selected_interval({:ok, selection}), do: {selection, false}
  defp selected_interval({:error, _}), do: {nil, true}

  defp selection_params(params, selection) when selection in [nil, false], do: params
  defp selection_params(params, selection), do: Map.put(params, "bin", to_string(selection.id))

  defp schedule_refresh(%{assigns: %{refresh_timer: nil}} = socket),
    do: assign(socket, :refresh_timer, Process.send_after(self(), :refresh, 1_000))

  defp schedule_refresh(socket), do: socket

  defp refresh(%{assigns: %{filters_valid?: false}} = socket), do: socket

  defp refresh(socket) do
    query = Filters.query(socket.assigns.filters)
    page = socket.assigns.page
    id = socket.assigns.selected_id
    selection = socket.assigns.selection

    image_query = selected_images_query(query, selection)

    socket
    |> assign(loading?: true, query_error?: false)
    |> start_async(:history, fn ->
      metadata = Monitoring.list_cameras(include_archived: true)
      cameras = Map.new(metadata, &{&1.id, "#{&1.branch} · #{&1.label}"})
      colors = Map.new(metadata, &{&1.id, Sentinel.Monitoring.Camera.color_value(&1.color)})

      with {:ok, activity} <- Timeline.activity(query) do
        %{
          episodes: AreaCaptures.list_images(image_query, page),
          total: AreaCaptures.count_images(image_query),
          episode: AreaCaptures.get_image(id),
          options: AreaCaptures.historical_options(),
          cameras: cameras,
          colors: colors,
          activity: activity
        }
      end
    end)
  end

  @impl true
  def handle_async(:history, {:ok, %{activity: _} = data}, socket) do
    camera_ids =
      Enum.uniq(
        data.options.cameras ++ Map.keys(data.cameras) ++ [socket.assigns.filters.camera_id]
      )
      |> Enum.reject(&(&1 == ""))

    zones = [{"Todas las áreas", ""} | data.options.zones]
    selected_zone = socket.assigns.filters.zone_id

    zones = zone_options(zones, selected_zone)

    socket =
      socket
      |> assign(
        loading?: false,
        query_error?: false,
        total: data.total,
        activity_total: data.activity.total,
        bin_count: data.activity.count,
        peak: data.activity.peak,
        interval_seconds: data.activity.step,
        ticks: chart_ticks(data.activity),
        legend: data.activity.legend,
        camera_colors: data.colors,
        episode: data.episode,
        camera_names: data.cameras,
        now: DateTime.utc_now(),
        camera_options: [
          {"Todas las cámaras", ""}
          | Enum.sort(Enum.map(camera_ids, &{Map.get(data.cameras, &1, &1), &1}))
        ],
        zone_options: zones
      )
      |> stream(:episodes, data.episodes, reset: true)
      |> stream(:timeline_bins, data.activity.bins, reset: true)

    {:noreply, resume_refresh(socket)}
  end

  def handle_async(:history, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:history, _, socket),
    do: {:noreply, assign(socket, loading?: false, query_error?: true)}

  defp selected_images_query(query, selection) when selection in [nil, false], do: query

  defp selected_images_query(query, selection),
    do: Map.merge(query, %{"from" => selection.from, "until" => selection.until})

  defp zone_options(zones, ""), do: zones

  defp zone_options(zones, selected_zone) do
    case Enum.any?(zones, &(elem(&1, 1) == selected_zone)) do
      true -> zones
      false -> zones ++ [{selected_zone, selected_zone}]
    end
  end

  defp resume_refresh(%{assigns: %{refresh_pending?: true}} = socket),
    do: socket |> assign(:refresh_pending?, false) |> refresh()

  defp resume_refresh(socket), do: socket

  defp page(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n in 1..10_000 -> n
      _ -> 1
    end
  end

  defp page(_), do: 1

  defp history_path(params, id \\ nil) do
    base = if id, do: "/area-captures/#{id}", else: "/area-captures"
    base <> "?" <> URI.encode_query(params)
  end

  defp page_path(params, page), do: history_path(Map.put(params, "page", page))
  defp camera_name(names, id), do: Map.get(names, id, id)

  defp selected_bin?(%{id: id}, id), do: true
  defp selected_bin?(_, _), do: false

  defp capture_count(1), do: "1 captura"
  defp capture_count(n), do: "#{n} capturas"

  defp interval_label(seconds) when seconds < 3600, do: "#{div(seconds, 60)} min"
  defp interval_label(seconds) when seconds < 86_400, do: "#{div(seconds, 3600)} h"
  defp interval_label(seconds), do: "#{div(seconds, 86_400)} días"

  defp bin_description(bin, names) do
    cameras =
      Enum.map_join(bin.cameras, ", ", fn camera ->
        "#{camera_name(names, camera.camera_id)}: #{camera.count}"
      end)

    "#{LocalTime.display(bin.from)} – #{LocalTime.display(bin.until)} CST · #{capture_count(bin.count)}. #{cameras}"
  end

  defp chart_ticks(activity) do
    seconds = DateTime.diff(activity.until, activity.from)
    format = if seconds <= 86_400, do: "%H:%M", else: "%d/%m %H:%M"

    for n <- 0..4 do
      at = DateTime.add(activity.from, div(seconds * n, 4))
      if n == 4 and seconds == 86_400, do: "24:00 CST", else: LocalTime.format(at, format)
    end
  end

  defp count_label(counts),
    do:
      Enum.map_join(Enum.sort(counts), " · ", fn {class, n} ->
        "#{if class == "0", do: "Personas", else: "Autos"}: #{n}"
      end)
end
