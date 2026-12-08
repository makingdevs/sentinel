defmodule SentinelWeb.AreaCapturesLive do
  use SentinelWeb, :live_view
  alias Sentinel.{AreaCaptures, LocalTime, Monitoring}
  alias Sentinel.AreaCaptures.Filters
  @keys ~w(camera_id zone_id from until)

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
     |> stream(:episodes, [])}
  end

  @impl true
  def handle_params(params, _, socket) do
    cs = Filters.changeset(Map.take(params, @keys))

    case Ecto.Changeset.apply_action(cs, :validate) do
      {:ok, filters} ->
        socket =
          assign(socket,
            filters: filters,
            filters_valid?: true,
            form: to_form(cs, as: :filters),
            params: Map.take(params, @keys),
            page: page(params["page"]),
            selected_id: params["id"],
            episode: nil
          )

        {:noreply, if(connected?(socket), do: refresh(socket), else: socket)}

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
           loading?: false
         )
         |> stream(:episodes, [], reset: true)}
    end
  end

  @impl true
  def handle_event("filter", %{"filters" => attrs}, socket) do
    cs = Filters.changeset(attrs)

    case Ecto.Changeset.apply_action(cs, :validate) do
      {:ok, filters} ->
        params =
          Map.new(@keys, fn key ->
            {key, to_string(Map.fetch!(Map.from_struct(filters), field(key)))}
          end)

        {:noreply, push_patch(socket, to: history_path(params))}

      {:error, cs} ->
        {:noreply, assign(socket, :form, to_form(cs, as: :filters))}
    end
  end

  def handle_event("retry", _, socket), do: {:noreply, refresh(socket)}

  defp field("camera_id"), do: :camera_id
  defp field("zone_id"), do: :zone_id
  defp field("from"), do: :from
  defp field("until"), do: :until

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

    {:noreply,
     if(socket.assigns.loading?,
       do: assign(socket, :refresh_pending?, true),
       else: refresh(socket)
     )}
  end

  defp schedule_refresh(%{assigns: %{refresh_timer: nil}} = socket),
    do: assign(socket, :refresh_timer, Process.send_after(self(), :refresh, 1_000))

  defp schedule_refresh(socket), do: socket

  defp refresh(%{assigns: %{filters_valid?: false}} = socket), do: socket

  defp refresh(socket) do
    query = Filters.query(socket.assigns.filters)
    page = socket.assigns.page
    id = socket.assigns.selected_id

    socket
    |> assign(loading?: true, query_error?: false)
    |> start_async(:history, fn ->
      cameras =
        Map.new(
          Monitoring.list_cameras(include_archived: true),
          &{&1.id, "#{&1.branch} · #{&1.label}"}
        )

      %{
        episodes: AreaCaptures.list_episodes(query, page),
        total: AreaCaptures.count_episodes(query),
        episode: AreaCaptures.get_episode(id),
        options: AreaCaptures.historical_options(),
        cameras: cameras
      }
    end)
  end

  @impl true
  def handle_async(:history, {:ok, data}, socket) do
    camera_ids =
      Enum.uniq(
        data.options.cameras ++ Map.keys(data.cameras) ++ [socket.assigns.filters.camera_id]
      )
      |> Enum.reject(&(&1 == ""))

    zones = [{"Todas las áreas", ""} | data.options.zones]
    selected_zone = socket.assigns.filters.zone_id

    zones =
      if selected_zone != "" and not Enum.any?(zones, &(elem(&1, 1) == selected_zone)),
        do: zones ++ [{selected_zone, selected_zone}],
        else: zones

    socket =
      socket
      |> assign(
        loading?: false,
        query_error?: false,
        total: data.total,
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

    {:noreply,
     if(socket.assigns.refresh_pending?,
       do: socket |> assign(:refresh_pending?, false) |> refresh(),
       else: socket
     )}
  end

  def handle_async(:history, {:exit, {:shutdown, :cancel}}, socket), do: {:noreply, socket}

  def handle_async(:history, _, socket),
    do: {:noreply, assign(socket, loading?: false, query_error?: true)}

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

  defp count_label(counts),
    do:
      Enum.map_join(Enum.sort(counts), " · ", fn {class, n} ->
        "#{if class == "0", do: "Personas", else: "Autos"}: #{n}"
      end)
end
