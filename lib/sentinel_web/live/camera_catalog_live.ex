defmodule SentinelWeb.CameraCatalogLive do
  use SentinelWeb, :live_view

  alias Sentinel.{LocalTime, Monitoring}
  alias Sentinel.Monitoring.{Camera, ProcessingSummary}

  @impl true
  def mount(_params, _session, socket) do
    subscribe(connected?(socket))

    {:ok,
     socket
     |> assign(:current_scope, nil)
     |> assign(:page_title, "Catálogo de cámaras")
     |> assign(:colors, Camera.colors())
     |> assign(:form, camera_form(%Camera{}))
     |> assign(:editing_id, nil)
     |> assign(:editor_open?, false)
     |> refresh()}
  end

  defp subscribe(false), do: :ok

  defp subscribe(true) do
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "area_capture_status")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "area_capture_settings")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "area_captures")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_status")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_rules")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_events")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "camera_catalog")
    Process.send_after(self(), :refresh_catalog, 15_000)
  end

  @impl true
  def handle_info(:refresh_catalog, socket) do
    Process.send_after(self(), :refresh_catalog, 15_000)
    {:noreply, refresh(socket)}
  end

  def handle_info({:area_status, _id, _status}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:area_settings_changed, _id}, socket), do: {:noreply, refresh(socket)}

  def handle_info({:area_capture, :failed, _id}, socket),
    do:
      {:noreply,
       socket
       |> put_flash(:error, "Falló el guardado de una captura de área; revisa el almacenamiento.")
       |> refresh()}

  def handle_info({:area_capture, _, _id}, socket), do: {:noreply, refresh(socket)}

  def handle_info({:visitor_status, _id, _status}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:camera_sources_changed, _id}, socket), do: {:noreply, refresh(socket)}
  def handle_info(:passages_pruned, socket), do: {:noreply, refresh(socket)}
  def handle_info({:rule_changed, _id}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:passage_saved, _id}, socket), do: {:noreply, refresh(socket)}
  def handle_info({:camera_changed, _id}, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    entries = Monitoring.admin_cameras()

    assign(socket,
      cameras: entries,
      processing_summary: ProcessingSummary.from_entries(entries),
      now: DateTime.utc_now()
    )
  end

  def summary_states do
    [
      {:active, "Procesando", "border-emerald-400/40 text-emerald-300"},
      {:saturated, "Saturadas", "border-amber-400/40 text-amber-300"},
      {:error, "Sin conexión", "border-rose-400/40 text-rose-300"},
      {:capacity, "Sin capacidad", "border-orange-400/40 text-orange-300"},
      {:loading, "Conectando", "border-sky-400/40 text-sky-300"},
      {:pending, "Pendientes", "border-slate-400/40 text-slate-300"}
    ]
  end

  @impl true
  def handle_event("edit", %{"id" => id}, socket) do
    camera = Monitoring.get_camera(id)

    {:noreply,
     assign(socket,
       editor_open?: true,
       editing_id: id,
       form: camera_form(camera)
     )}
  end

  def handle_event("new", _params, socket) do
    {:noreply, assign(socket, editor_open?: true, editing_id: nil, form: camera_form(%Camera{}))}
  end

  def handle_event("close_editor", _params, socket) do
    {:noreply, assign(socket, editor_open?: false, editing_id: nil, form: camera_form(%Camera{}))}
  end

  def handle_event("validate", %{"camera" => attrs}, socket) do
    camera =
      cond do
        socket.assigns.editing_id -> Monitoring.get_camera(socket.assigns.editing_id)
        true -> %Camera{}
      end

    changeset = Camera.changeset(camera, attrs) |> Map.put(:action, :validate)
    {:noreply, assign(socket, :form, to_form(changeset, as: :camera))}
  end

  def handle_event("save", %{"camera" => attrs}, socket) do
    attrs =
      if socket.assigns.editing_id,
        do: Map.put(attrs, "id", socket.assigns.editing_id),
        else: attrs

    sources = %{
      "principal" => Map.get(attrs, "principal"),
      "secundaria" => Map.get(attrs, "secundaria")
    }

    case Monitoring.save_camera(Map.drop(attrs, ["principal", "secundaria"]), sources) do
      {:ok, _camera} ->
        {:noreply,
         socket
         |> assign(
           editor_open?: false,
           editing_id: nil,
           form: camera_form(%Camera{})
         )
         |> refresh()
         |> put_flash(:info, "Canal guardado.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        changeset = %{changeset | params: Map.merge(changeset.params || %{}, sources)}
        {:noreply, assign(socket, :form, to_form(changeset, as: :camera))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "No se pudo guardar el canal.")}
    end
  end

  def handle_event("archive", %{"id" => id}, socket) do
    case Monitoring.archive_camera(id) do
      {:ok, _} -> {:noreply, refresh(socket)}
      _ -> {:noreply, put_flash(socket, :error, "No se pudo archivar el canal.")}
    end
  end

  def handle_event("restore", %{"id" => id}, socket) do
    case Monitoring.restore_camera(id) do
      {:ok, _} -> {:noreply, refresh(socket)}
      _ -> {:noreply, put_flash(socket, :error, "No se pudo restaurar el canal.")}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  def processing_engine("elixir"), do: "Elixir · ONNX"
  def processing_engine("python"), do: "Python · YOLO"
  def processing_engine(_), do: "Sin motor"

  defp camera_form(camera), do: to_form(Camera.changeset(camera, %{}), as: :camera)

  def area_text(%{area_enabled: false}), do: "Deshabilitado"
  def area_text(%{area_status: :no_areas}), do: "Sin áreas habilitadas"
  def area_text(%{area_status: :capacity}), do: "Sin capacidad"
  def area_text(%{area_status: :error}), do: "Sin conexión"
  def area_text(%{area_status: :loading}), do: "Conectando"
  def area_text(%{area_status: :saturated}), do: "Saturado"
  def area_text(%{area_status: :active, area_last_capture: nil}), do: "Procesando · sin capturas"
  def area_text(%{area_status: :active}), do: "Procesando áreas"
  def area_text(_), do: "Habilitado · pendiente de iniciar"

  def area_badge_class(entry),
    do:
      counting_badge_class(%{
        counting_enabled: entry.area_enabled,
        counting_status: entry.area_status
      })

  def counting_text(%{counting_enabled: false}), do: "Deshabilitado"
  def counting_text(%{counting_status: :capacity}), do: "Sin capacidad"
  def counting_text(%{counting_status: :error}), do: "Sin conexión"
  def counting_text(%{counting_status: :loading}), do: "Conectando"

  def counting_text(%{counting_status: :active, last_capture: nil}),
    do: "Contando, sin eventos registrados"

  def counting_text(%{counting_status: :active}), do: "Contando"
  def counting_text(%{counting_status: :saturated}), do: "Saturado"
  def counting_text(_camera), do: "Deshabilitado"

  def counting_badge_class(%{counting_enabled: false}),
    do:
      "rounded-full bg-slate-400/10 px-2.5 py-1 font-medium text-slate-300 ring-1 ring-inset ring-slate-400/20"

  def counting_badge_class(%{counting_status: :active}),
    do:
      "rounded-full bg-emerald-400/15 px-2.5 py-1 font-medium text-emerald-300 ring-1 ring-inset ring-emerald-400/30"

  def counting_badge_class(%{counting_status: :loading}),
    do:
      "rounded-full bg-sky-400/15 px-2.5 py-1 font-medium text-sky-300 ring-1 ring-inset ring-sky-400/30"

  def counting_badge_class(%{counting_status: :capacity}),
    do:
      "rounded-full bg-orange-400/15 px-2.5 py-1 font-medium text-orange-300 ring-1 ring-inset ring-orange-400/30"

  def counting_badge_class(%{counting_status: :saturated}),
    do:
      "rounded-full bg-amber-400/15 px-2.5 py-1 font-medium text-amber-300 ring-1 ring-inset ring-amber-400/30"

  def counting_badge_class(%{counting_status: :error}),
    do:
      "rounded-full bg-rose-400/15 px-2.5 py-1 font-medium text-rose-300 ring-1 ring-inset ring-rose-400/30"

  def counting_badge_class(_camera),
    do:
      "rounded-full bg-slate-400/10 px-2.5 py-1 font-medium text-slate-300 ring-1 ring-inset ring-slate-400/20"
end
