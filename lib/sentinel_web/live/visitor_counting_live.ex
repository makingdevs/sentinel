defmodule SentinelWeb.VisitorCountingLive do
  use SentinelWeb, :live_view
  alias Sentinel.{LocalTime, Monitoring, VisitorCounting}
  alias Sentinel.VisitorCounting.{Filters, Timeline}

  @filter_keys ~w(camera_id direction from until mode day scope interval_from interval_until operational branch_id as_of hour)
  @state_keys @filter_keys ++ ~w(page group_page group bin selection_from selection_until)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_events")
      Phoenix.PubSub.subscribe(Sentinel.PubSub, "camera_catalog")
      Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_rules")
      Process.send_after(self(), :retention_refresh, 60_000)
    end

    changeset = Filters.changeset(%{})

    {:ok,
     socket
     |> assign(
       page_title: "Historial de cruces",
       current_scope: nil,
       filters: Ecto.Changeset.apply_changes(changeset),
       form: to_form(changeset, as: :filters),
       camera_metadata: %{},
       camera_options: [{"Todas las cámaras", ""}],
       legend: [],
       now: DateTime.utc_now(),
       more_images?: false,
       page: 1,
       group_page: 1,
       totals: %{entry: 0, exit: 0},
       event: nil,
       event_id: nil,
       preserve_history?: false,
       history_loaded?: false,
       url_params: %{},
       peak: 1,
       bins: [],
       group_count: 0,
       image_count: 0,
       refresh_pending?: false,
       loading?: false,
       query_error?: false,
       selection: nil,
       selection_notice?: false,
       refresh_timer: nil
     )
     |> stream(:groups, [])
     |> stream(:events, [])}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    changeset = Filters.changeset(Map.take(params, @filter_keys))

    case Ecto.Changeset.apply_action(changeset, :validate) do
      {:ok, filters} ->
        socket =
          socket
          |> assign(
            preserve_history?:
              socket.assigns.history_loaded? and
                socket.assigns.url_params == Map.take(params, @state_keys) and
                socket.assigns.event_id != safe_event_id(params["event_id"]),
            filters: filters,
            form: to_form(changeset, as: :filters),
            url_params: Map.take(params, @state_keys),
            selection_notice?:
              socket.assigns.selection_notice? and
                socket.assigns.url_params == Map.take(params, @state_keys),
            event: nil,
            event_id: safe_event_id(params["event_id"]),
            page: page(params["page"]),
            group_page: page(params["group_page"])
          )

        {:noreply, if(connected?(socket), do: refresh(socket), else: socket)}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :filters))}
    end
  end

  defp camera_metadata(cameras) do
    Map.new(cameras, &{&1.id, Map.take(&1, [:label, :branch, :color])})
  end

  defp camera_name(metadata, id) do
    case metadata[id] do
      %{branch: branch, label: label} -> "#{branch} · #{label}"
      nil -> id
    end
  end

  defp camera_options(metadata, ids, selected_id) do
    options =
      ids
      |> Enum.uniq()
      |> Enum.map(&{camera_name(metadata, &1), &1})
      |> Enum.sort()

    options =
      if selected_id != "" and selected_id not in ids,
        do:
          options ++
            [{"#{camera_name(metadata, selected_id)} (sin actividad disponible)", selected_id}],
        else: options

    [{"Todas las cámaras", ""} | options]
  end

  defp legend(bins, metadata) do
    bins
    |> Enum.flat_map(& &1.cameras)
    |> Enum.reduce(%{}, fn segment, counts ->
      Map.update(counts, segment.camera_id, segment.count, &(&1 + segment.count))
    end)
    |> Enum.sort_by(fn {id, _count} -> {camera_name(metadata, id), id} end)
  end

  def channel_color(color), do: Sentinel.Monitoring.Camera.color_value(color)

  def bin_description(bin, metadata) do
    channel_counts =
      Enum.map_join(bin.cameras, ", ", fn camera ->
        name = camera_name(metadata, camera.camera_id)
        "#{name}: #{camera.count}"
      end)

    base = "#{bin_time(bin.id)} CST: #{image_count_text(bin.count)}"
    if channel_counts == "", do: base, else: base <> ". " <> channel_counts
  end

  defp image_count_text(1), do: "1 imagen"
  defp image_count_text(count), do: "#{count} imágenes"

  @impl true
  def handle_event("filter", %{"filters" => attrs}, socket) do
    attrs =
      Map.merge(
        Map.take(
          socket.assigns.url_params,
          ~w(scope interval_from interval_until operational branch_id as_of hour)
        ),
        attrs
      )

    changeset = Filters.changeset(attrs)

    case Ecto.Changeset.apply_action(changeset, :validate) do
      {:ok, filters} ->
        params = Filters.params(filters)

        {:noreply, push_patch(socket, to: history_path(params))}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :filters))}
    end
  end

  def handle_event("page", %{"direction" => direction}, socket)
      when direction in ~w(next previous) do
    delta = page_delta(direction)
    {:noreply, patch(socket, %{"page" => to_string(page(socket.assigns.page + delta))})}
  end

  def handle_event("group_page", %{"direction" => direction}, socket)
      when direction in ~w(next previous) do
    delta = page_delta(direction)

    {:noreply,
     patch(socket, %{"group_page" => to_string(page(socket.assigns.group_page + delta))})}
  end

  def handle_event("select_group", %{"id" => id}, socket),
    do: {:noreply, patch_selection(socket, %{"group" => id})}

  def handle_event("select_bin", %{"id" => id}, socket),
    do: {:noreply, patch_selection(socket, %{"bin" => id})}

  def handle_event("reset_selection", _, socket), do: {:noreply, patch_selection(socket, %{})}
  def handle_event("retry", _, socket), do: {:noreply, refresh(socket)}

  defp patch_selection(socket, selection) do
    params =
      socket.assigns.url_params
      |> Map.drop(~w(group bin selection_from selection_until page))
      |> Map.merge(selection)

    push_patch(socket, to: history_path(params))
  end

  defp patch(socket, updates),
    do: push_patch(socket, to: history_path(Map.merge(socket.assigns.url_params, updates)))

  @impl true
  def handle_info({:camera_changed, _id}, socket), do: {:noreply, refresh(socket)}

  # Processor reconnects do not change persisted history or require an image reload.
  def handle_info({:visitor_status, _id, _status}, socket), do: {:noreply, socket}

  def handle_info({:rule_changed, _id}, socket), do: {:noreply, schedule_refresh(socket)}

  def handle_info({:camera_sources_changed, _id}, socket),
    do: {:noreply, schedule_refresh(socket)}

  def handle_info({:passage_saved, _}, socket), do: {:noreply, schedule_refresh(socket)}
  def handle_info(:passages_pruned, socket), do: {:noreply, schedule_refresh(socket)}

  def handle_info(:retention_refresh, socket) do
    Process.send_after(self(), :retention_refresh, 60_000)
    {:noreply, schedule_refresh(socket)}
  end

  def handle_info({:refresh, token}, %{assigns: %{refresh_timer: {_, token}}} = socket),
    do: {:noreply, socket |> assign(:refresh_timer, nil) |> refresh()}

  def handle_info({:refresh, _}, socket), do: {:noreply, socket}

  defp schedule_refresh(%{assigns: %{refresh_timer: nil}} = socket) do
    token = make_ref()
    timer = Process.send_after(self(), {:refresh, token}, 1_000)
    assign(socket, :refresh_timer, {timer, token})
  end

  defp schedule_refresh(socket), do: socket

  defp refresh(%{assigns: %{loading?: true}} = socket),
    do: assign(socket, :refresh_pending?, true)

  defp refresh(socket) do
    filters = socket.assigns.filters
    params = socket.assigns.url_params
    page = socket.assigns.page
    group_page = socket.assigns.group_page
    event_id = socket.assigns.event_id

    socket
    |> assign(loading?: true, query_error?: false)
    |> start_async(:history, fn -> load(filters, params, page, group_page, event_id) end)
  end

  defp load(%{mode: "range"} = filters, params, page, _, event_id) do
    query = Filters.query(filters)
    metadata = camera_metadata(Monitoring.list_cameras(include_archived: true))
    events = VisitorCounting.list_events(query, page)

    %{
      events: events,
      more_images?: length(events) == 24,
      metadata: metadata,
      camera_ids: Map.keys(metadata),
      totals: VisitorCounting.totals(query),
      activity: %{bins: [], groups: [], group_count: 0, image_count: 0},
      event: VisitorCounting.get_event(event_id),
      params: params,
      selection: nil,
      notice?: false
    }
  end

  defp load(filters, params, page, group_page, event_id) do
    eligible_ids = VisitorCounting.enabled_camera_ids()
    metadata = camera_metadata(Monitoring.list_cameras(include_archived: true))

    query =
      Map.merge(Filters.query(filters), %{
        "camera_id" => filters.camera_id,
        "direction" => filters.direction,
        "camera_ids" => eligible_ids
      })

    with {:ok, activity} <- Timeline.activity(filters.day, query, group_page),
         {:ok, totals} <- Timeline.totals(filters.day, query) do
      {selection, resolved, notice?} = resolve_selection(filters.day, query, params)
      image_page = selected_image_page(resolved, page)

      {:ok, events, more_images?} =
        Timeline.images_page(filters.day, query, selection, image_page)

      resolved =
        resolved
        |> drop_empty_page("page", image_page, events)
        |> drop_empty_page("group_page", group_page, activity.groups)

      %{
        events: events,
        totals: totals,
        activity: activity,
        event: daily_event(event_id, filters, eligible_ids),
        more_images?: more_images?,
        metadata: metadata,
        camera_ids: activity.camera_ids,
        params: resolved,
        selection: selection,
        notice?: notice?
      }
    end
  end

  defp daily_event(event_id, filters, eligible_ids) do
    with %{camera_id: id, direction: direction} = event <- VisitorCounting.get_event(event_id),
         true <- id in eligible_ids,
         true <- filters.camera_id in ["", id],
         true <- filters.direction in ["", direction],
         true <- filters.day == LocalTime.date(image_at(event)) do
      event
    else
      _ -> nil
    end
  end

  defp image_at(event), do: event.snapshot_received_at || event.crossed_at

  defp resolve_selection(day, query, %{"group" => id} = params) do
    with {id, ""} <- parse_integer(id),
         {:ok, group} <- Timeline.group(day, query, id) do
      {from, until} = fixed_bounds(params, group)

      resolved =
        Map.merge(params, %{
          "selection_from" => DateTime.to_iso8601(from),
          "selection_until" => DateTime.to_iso8601(until)
        })

      {{:group, id, from, until}, resolved, false}
    else
      _ -> {nil, Map.drop(params, ~w(group selection_from selection_until page)), true}
    end
  end

  defp resolve_selection(_, _, %{"bin" => bin} = params) do
    case parse_integer(bin) do
      {bin, ""} when bin in 0..287 -> {{:bin, bin}, params, false}
      _ -> {nil, Map.delete(params, "bin"), true}
    end
  end

  defp resolve_selection(_, _, params), do: {nil, params, false}

  defp parse_integer(value) when is_binary(value), do: Integer.parse(value)
  defp parse_integer(_), do: :error

  defp parse_selection_time(value) when is_binary(value), do: DateTime.from_iso8601(value)
  defp parse_selection_time(_), do: :error

  defp fixed_bounds(params, group) do
    with {:ok, from, 0} <- parse_selection_time(params["selection_from"]),
         {:ok, until, 0} <- parse_selection_time(params["selection_until"]),
         true <- DateTime.compare(from, until) != :gt,
         true <- Sentinel.LocalTime.date(from) == Sentinel.LocalTime.date(group.started_at),
         true <- Sentinel.LocalTime.date(until) == Sentinel.LocalTime.date(group.started_at),
         true <- DateTime.compare(from, group.ended_at) != :gt,
         true <- DateTime.compare(until, group.started_at) != :lt do
      {from, until}
    else
      _ -> {group.started_at, group.ended_at}
    end
  end

  @impl true
  def handle_async(:history, _result, %{assigns: %{refresh_pending?: true}} = socket) do
    {:noreply, socket |> assign(loading?: false, refresh_pending?: false) |> refresh()}
  end

  def handle_async(:history, {:ok, %{events: events} = data}, socket) do
    activity = data.activity

    socket =
      socket
      |> assign(
        loading?: false,
        history_loaded?: true,
        query_error?: false,
        event: data.event,
        totals: data.totals,
        more_images?: data.more_images?,
        camera_metadata: data.metadata,
        camera_options:
          camera_options(data.metadata, data.camera_ids, socket.assigns.filters.camera_id),
        legend: legend(activity.bins, data.metadata),
        now: DateTime.utc_now(),
        peak: Enum.reduce(activity.bins, 1, &max(&1.count, &2)),
        bins: activity.bins,
        group_count: activity.group_count,
        image_count: activity.image_count,
        selection: data.selection,
        selection_notice?: data.notice? or socket.assigns.selection_notice?
      )

    {:noreply,
     socket
     |> apply_history_streams(events, activity.groups)
     |> patch_resolved_params(data.params)}
  end

  def handle_async(:history, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:history, _, socket),
    do: {:noreply, assign(socket, loading?: false, query_error?: true)}

  defp page_delta("next"), do: 1
  defp page_delta("previous"), do: -1

  defp selected_image_page(%{"page" => _}, page), do: page
  defp selected_image_page(_params, _page), do: 1

  defp drop_empty_page(params, key, page, []) when page > 1, do: Map.delete(params, key)
  defp drop_empty_page(params, _key, _page, _items), do: params

  defp apply_history_streams(%{assigns: %{preserve_history?: true}} = socket, _events, _groups),
    do: assign(socket, :preserve_history?, false)

  defp apply_history_streams(socket, events, groups) do
    socket
    |> stream(:events, events, reset: true)
    |> stream(:groups, groups, reset: true)
  end

  defp patch_resolved_params(%{assigns: %{url_params: params}} = socket, params), do: socket

  defp patch_resolved_params(socket, params) do
    push_patch(assign(socket, :url_params, params),
      to: history_path(params, socket.assigns.event_id),
      replace: true
    )
  end

  defp safe_event_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 -> Integer.to_string(id)
      _ -> nil
    end
  end

  defp safe_event_id(_), do: nil

  defp page(value) when is_integer(value), do: max(1, min(10_000, value))

  defp page(value) when is_binary(value) do
    case Integer.parse(value) do
      {number, ""} -> page(number)
      _ -> 1
    end
  end

  defp page(_), do: 1

  defp history_path(params, event_id \\ nil) do
    base = if event_id, do: "/visitors/events/#{event_id}", else: "/visitors"
    base <> "?" <> URI.encode_query(Map.filter(params, fn {_, value} -> is_binary(value) end))
  end

  defp detail_path(params, event_id), do: history_path(params, event_id)

  defp mode_path(params, mode),
    do:
      history_path(
        params
        |> Map.drop(~w(page group_page group bin selection_from selection_until))
        |> Map.put("mode", mode)
      )

  defp selected_group?({:group, id, _, _}, id), do: true
  defp selected_group?(_, _), do: false
  defp selected_bin?({:bin, id}, id), do: true
  defp selected_bin?(_, _), do: false

  defp bin_time(bin),
    do:
      "#{String.pad_leading(to_string(div(bin * 5, 60)), 2, "0")}:#{String.pad_leading(to_string(rem(bin * 5, 60)), 2, "0")}"

  attr :event, :any, required: true
  attr :detail, :boolean, default: false
  attr :relative, :boolean, default: false

  defp snapshot_provenance(assigns) do
    ~H"""
    <div
      id={"snapshot-provenance-#{if @detail, do: "detail", else: "card"}-#{@event.id}"}
      class="mt-3 text-xs leading-5 text-slate-400"
    >
      <span class={[
        "inline-flex rounded-md border px-2 py-0.5 font-medium",
        if(@event.snapshot_quality == "primary",
          do: "border-teal-300/30 text-teal-200",
          else: "border-slate-600 text-slate-300"
        )
      ]}>
        {case @event.snapshot_quality do
          "primary" -> "Primaria · cuadro completo"
          "secondary" -> "Secundaria · respaldo"
          _ -> "Secundaria histórica"
        end}
      </span>
      <span :if={@event.snapshot_width} class="ml-2 tabular-nums">{@event.snapshot_width} × {@event.snapshot_height} px</span>
      <p :if={@event.snapshot_fallback_reason}>
        Motivo: {fallback_label(@event.snapshot_fallback_reason)}
      </p>
      <p :if={@detail}>Cruce: {Sentinel.LocalTime.display(@event.crossed_at)} CST</p>
      <p :if={!@relative and @event.snapshot_received_at}>
        Imagen recibida: {Sentinel.LocalTime.display(@event.snapshot_received_at)} CST
      </p>
      <p :if={!@event.snapshot_received_at}>Hora de recepción y dimensiones desconocidas.</p>
      <p :if={@detail and @event.snapshot_quality == "primary"}>
        Captura nativa sin recuadro de detección. La recepción aproxima el momento del cruce; no implica sincronización de exposición entre canales.
      </p>
      <p :if={@detail and @event.tracking_width}>
        Seguimiento secundario: {@event.tracking_width} × {@event.tracking_height} px
      </p>
    </div>
    """
  end

  defp fallback_label(reason) do
    Map.get(
      %{
        "missing" => "sin imagen primaria disponible",
        "unavailable" => "canal primario no disponible",
        "stale" => "imagen primaria fuera de la ventana temporal",
        "future" => "imagen primaria posterior al cuadro del cruce",
        "generation_mismatch" => "la fuente primaria cambió",
        "over_budget" => "límite de recursos",
        "oversized" => "imagen primaria excede los límites"
      },
      reason,
      "sin imagen primaria disponible"
    )
  end
end
