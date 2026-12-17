defmodule SentinelWeb.CameraLive do
  use SentinelWeb, :live_view

  alias Sentinel.DetectionZones
  alias SentinelWeb.DetectionZoneEditor, as: ZoneEditor
  alias Sentinel.Monitoring
  alias SentinelWeb.CountingStatusComponent

  @limit 8

  @impl true
  def mount(_params, _session, socket) do
    visitor_access? = SentinelWeb.VisitorAccess.socket_allowed?(socket)
    subscribe(connected?(socket), visitor_access?)

    {:ok,
     socket
     |> assign(
       page_title: "Cámaras",
       current_scope: nil,
       visitor_access?: visitor_access?,
       selected: %{},
       camera_count: 0,
       camera_options: Monitoring.camera_options(),
       form: to_form(%{"camera_id" => ""}, as: :selection)
     )
     |> stream(:cameras, [])}
  end

  @impl true
  def handle_params(%{"camera_id" => id}, _uri, socket) when is_binary(id),
    do: handle_event("add", %{"selection" => %{"camera_id" => id}}, socket)

  def handle_params(_, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("add", %{"selection" => %{"camera_id" => id}}, socket) do
    cond do
      Map.has_key?(socket.assigns.selected, id) ->
        {:noreply, socket}

      socket.assigns.camera_count >= @limit ->
        {:noreply, put_flash(socket, :error, "Puedes ver hasta ocho cámaras a la vez.")}

      true ->
        with {:ok, camera} <- Monitoring.fetch_camera(id),
             {:ok, url} <- Monitoring.player_url(id, "secundaria") do
          card =
            Map.merge(camera, %{
              quality: "secundaria",
              generation: 0,
              url: url,
              engine: "off",
              area_processing_form: nil,
              zones_editor: nil,
              zones_open?: false,
              zones_loading: nil,
              counting_form: nil,
              counting_rule: nil
            })

          if socket.assigns.visitor_access? and connected?(socket),
            do: DetectionZones.subscribe(id)

          {:noreply,
           socket
           |> put_card(card)
           |> assign(:form, to_form(%{"camera_id" => ""}, as: :selection))}
        else
          {:error, _reason} -> {:noreply, camera_error(socket)}
        end
    end
  end

  def handle_event("remove", %{"id" => id}, socket) do
    case Map.pop(socket.assigns.selected, id) do
      {nil, _selected} ->
        {:noreply, socket}

      {card, selected} ->
        {:noreply,
         socket
         |> assign(selected: selected, camera_count: map_size(selected))
         |> stream_delete(:cameras, card)}
    end
  end

  def handle_event("clear", _params, socket) do
    {:noreply,
     socket
     |> assign(selected: %{}, camera_count: 0)
     |> stream(:cameras, [], reset: true)}
  end

  def handle_event("quality", %{"id" => id, "quality" => %{"value" => quality}}, socket) do
    update_player(socket, id, quality, false)
  end

  def handle_event("engine", %{"id" => id, "detection" => %{"engine" => engine}}, socket) do
    with {:ok, card} <- Map.fetch(socket.assigns.selected, id),
         {:ok, url} <- Monitoring.player_url(id, card.quality, engine) do
      card = %{card | engine: engine, url: url, generation: card.generation + 1}
      {:noreply, put_card(socket, card)}
    else
      _ ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Este detector no está disponible en el servidor. Prueba el otro motor o desactiva la detección."
         )}
    end
  end

  def handle_event("retry", %{"id" => id}, socket) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, card} -> update_player(socket, id, card.quality, true)
      :error -> {:noreply, camera_error(socket)}
    end
  end

  def handle_event(
        "configure-counting",
        %{"id" => id},
        %{assigns: %{visitor_access?: true}} = socket
      ) do
    with {:ok, card} <- Map.fetch(socket.assigns.selected, id) do
      changeset = Sentinel.VisitorCounting.change_rule(id)
      {:noreply, put_counting_form(socket, %{card | zones_open?: false}, changeset)}
    else
      _ -> {:noreply, camera_error(socket)}
    end
  end

  def handle_event(
        "line",
        %{"id" => id, "line" => line},
        %{assigns: %{visitor_access?: true}} = socket
      )
      when is_map(line) do
    with {:ok, %{counting_form: %Phoenix.HTML.Form{} = form} = card} <-
           Map.fetch(socket.assigns.selected, id) do
      attrs = Map.merge(form.params, Map.take(line, ~w(x1 y1 x2 y2)))
      changeset = Sentinel.VisitorCounting.change_rule(id, attrs) |> Map.put(:action, :validate)
      {:noreply, put_counting_form(socket, card, changeset)}
    else
      _ -> {:noreply, camera_error(socket)}
    end
  end

  def handle_event(
        "validate-counting",
        %{"id" => id, "rule" => attrs},
        %{assigns: %{visitor_access?: true}} = socket
      ) do
    with {:ok, card} <- Map.fetch(socket.assigns.selected, id) do
      changeset = Sentinel.VisitorCounting.change_rule(id, attrs) |> Map.put(:action, :validate)
      {:noreply, put_counting_form(socket, card, changeset)}
    else
      _ -> {:noreply, camera_error(socket)}
    end
  end

  def handle_event(
        "save-counting",
        %{"id" => id, "rule" => attrs},
        %{assigns: %{visitor_access?: true}} = socket
      ) do
    with {:ok, card} <- Map.fetch(socket.assigns.selected, id) do
      case Sentinel.VisitorCounting.configure_rule(id, attrs) do
        {:ok, rule} ->
          {:noreply,
           socket
           |> put_counting_form(card, Sentinel.VisitorCounting.Rule.changeset(rule, %{}))
           |> put_flash(:info, "Regla de conteo guardada.")}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, put_counting_form(socket, card, changeset)}
      end
    else
      _ -> {:noreply, camera_error(socket)}
    end
  end

  def handle_event("close-counting", %{"id" => id}, socket) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, card} ->
        {:noreply, put_card(socket, %{card | counting_form: nil, counting_rule: nil})}

      _ ->
        {:noreply, camera_error(socket)}
    end
  end

  def handle_event(
        "configure-zones",
        %{"id" => id},
        %{assigns: %{visitor_access?: true}} = socket
      ) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, %{zones_editor: nil} = card} ->
        load_zones(socket, card)

      {:ok, card} ->
        {:noreply,
         put_card(socket, %{card | zones_open?: true, counting_form: nil, counting_rule: nil})}

      _ ->
        {:noreply, camera_error(socket)}
    end
  end

  def handle_event("reload-zones", %{"id" => id}, %{assigns: %{visitor_access?: true}} = socket) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, card} -> load_zones(socket, card)
      _ -> {:noreply, camera_error(socket)}
    end
  end

  def handle_event("close-zones", %{"id" => id}, %{assigns: %{visitor_access?: true}} = socket) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, card} ->
        {:noreply,
         put_card(socket, %{
           card
           | zones_editor: nil,
             zones_open?: false,
             zones_loading: nil,
             area_processing_form: nil
         })}

      _ ->
        {:noreply, camera_error(socket)}
    end
  end

  def handle_event("add-zone", %{"id" => id}, %{assigns: %{visitor_access?: true}} = socket),
    do: edit_zones(socket, id, &ZoneEditor.add/1)

  def handle_event(
        "select-zone",
        %{"id" => id, "key" => key},
        %{assigns: %{visitor_access?: true}} = socket
      ),
      do: edit_zone(socket, id, key, fn editor -> %{editor | selected: key} end)

  def handle_event(
        "delete-zone",
        %{"id" => id, "key" => key},
        %{assigns: %{visitor_access?: true}} = socket
      ),
      do: edit_zone(socket, id, key, &ZoneEditor.delete(&1, key))

  def handle_event(
        "validate-zone",
        %{"id" => id, "key" => key, "zone" => attrs},
        %{assigns: %{visitor_access?: true}} = socket
      )
      when is_map(attrs), do: edit_zone(socket, id, key, &ZoneEditor.update(&1, key, attrs))

  def handle_event(
        "zone-geometry",
        %{"id" => id, "key" => key, "vertices" => points},
        %{assigns: %{visitor_access?: true}} = socket
      )
      when is_list(points) and length(points) <= 12,
      do: edit_zone(socket, id, key, &ZoneEditor.update(&1, key, %{"vertices" => points}))

  def handle_event(
        "zone-add-point",
        %{"id" => id, "key" => key},
        %{assigns: %{visitor_access?: true}} = socket
      ) do
    edit_zone(socket, id, key, fn editor ->
      item = Enum.find(editor.entries, &(&1.key == key))
      points = item.params["vertices"]

      if length(points) < 12 do
        ZoneEditor.update(editor, key, %{"vertices" => points ++ [%{"x" => 0.5, "y" => 0.5}]})
      else
        editor
      end
    end)
  end

  def handle_event(
        "zone-undo",
        %{"id" => id, "key" => key},
        %{assigns: %{visitor_access?: true}} = socket
      ) do
    edit_zone(socket, id, key, fn editor ->
      item = Enum.find(editor.entries, &(&1.key == key))
      ZoneEditor.update(editor, key, %{"vertices" => Enum.drop(item.params["vertices"], -1)})
    end)
  end

  def handle_event("save-zones", %{"id" => id}, %{assigns: %{visitor_access?: true}} = socket) do
    with {:ok, %{zones_open?: true, zones_editor: editor} = card} when not is_nil(editor) <-
           Map.fetch(socket.assigns.selected, id) do
      case DetectionZones.save_zone_set(id, editor.base, ZoneEditor.attrs(editor)) do
        {:ok, saved} ->
          editor = %{
            ZoneEditor.new(saved)
            | message:
                "Guardado · revisión #{saved.revision}. Los segmentos anteriores conservan la configuración previa."
          }

          {:noreply, put_card(socket, %{card | zones_editor: editor})}

        {:error, %Ecto.Changeset{} = changeset} ->
          conflict? = Keyword.has_key?(changeset.errors, :revision)

          editor = %{
            editor
            | conflict?: conflict?,
              message:
                if(conflict?,
                  do:
                    "Otra persona guardó cambios. Tu borrador se conserva; recarga para continuar.",
                  else: "Revisa los campos y dibuja polígonos válidos antes de guardar."
                )
          }

          {:noreply, put_card(socket, %{card | zones_editor: editor})}

        {:error, _} ->
          {:noreply, camera_error(socket)}
      end
    else
      _ -> {:noreply, camera_error(socket)}
    end
  end

  def handle_event(
        "save-area-processing",
        %{"id" => id, "area_processing" => attrs},
        %{assigns: %{visitor_access?: true}} = socket
      )
      when is_map(attrs) do
    with {:ok, %{zones_open?: true, zones_loading: nil, zones_editor: editor} = card}
         when not is_nil(editor) <- Map.fetch(socket.assigns.selected, id) do
      case DetectionZones.configure_capture(id, attrs) do
        {:ok, saved} ->
          # Advancing only our own revision preserves a polygon draft without
          # allowing it to overwrite a concurrent save from another editor.
          editor = advance_zone_revision(editor, saved)

          {:noreply,
           socket
           |> put_card(%{
             card
             | zones_editor: editor,
               area_processing_form: area_processing_form(saved)
           })
           |> put_flash(:info, "Procesamiento de áreas actualizado; continúa sin espectadores.")}

        {:error, %Ecto.Changeset{} = cs} ->
          {:noreply,
           put_card(socket, %{
             card
             | area_processing_form:
                 to_form(cs, as: :area_processing, id: "area-processing-#{id}")
           })}

        {:error, _} ->
          {:noreply, camera_error(socket)}
      end
    else
      _ -> {:noreply, camera_error(socket)}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, camera_error(socket)}

  @impl true
  def handle_info(:counting_status, socket) do
    Process.send_after(self(), :counting_status, 2_000)

    cond do
      socket.assigns.visitor_access? ->
        for {id, _card} <- socket.assigns.selected do
          refresh_counting(id)
        end

      true ->
        nil
    end

    {:noreply, socket}
  end

  def handle_info({:visitor_status, id, _status}, socket) do
    cond do
      socket.assigns.visitor_access? and Map.has_key?(socket.assigns.selected, id) ->
        refresh_counting(id)

      true ->
        nil
    end

    {:noreply, socket}
  end

  def handle_info({:zones_changed, id, revision}, socket) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, %{zones_editor: editor} = card}
      when not is_nil(editor) and revision > editor.base.revision ->
        editor = %{
          editor
          | conflict?: true,
            message:
              "La configuración compartida cambió. Tu borrador se conserva; recarga antes de guardar."
        }

        {:noreply, put_card(socket, %{card | zones_editor: editor})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info({:camera_changed, _id}, socket) do
    options = Monitoring.camera_options()

    selected =
      Map.new(socket.assigns.selected, fn {id, card} ->
        case Monitoring.fetch_camera(id) do
          {:ok, metadata} -> {id, Map.merge(card, metadata)}
          _ -> {id, card}
        end
      end)

    socket = assign(socket, camera_options: options, selected: selected)

    socket =
      Enum.reduce(selected, socket, fn {_id, card}, acc -> stream_insert(acc, :cameras, card) end)

    {:noreply, socket}
  end

  @impl true
  def handle_async({:zones, id, token}, {:ok, base}, socket) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, %{zones_loading: ^token} = card} ->
        {:noreply,
         put_card(socket, %{
           card
           | zones_editor: ZoneEditor.new(base),
             zones_loading: nil,
             area_processing_form: area_processing_form(base)
         })}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_async({:zones, id, token}, {:exit, _}, socket) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, %{zones_loading: ^token} = card} ->
        {:noreply,
         socket
         |> put_card(%{card | zones_loading: nil})
         |> put_flash(:error, "No se pudieron cargar las áreas. Reintenta.")}

      _ ->
        {:noreply, socket}
    end
  end

  defp load_zones(socket, card) do
    id = card.id
    token = Ecto.UUID.generate()

    {:noreply,
     socket
     |> put_card(%{
       card
       | area_processing_form: nil,
         zones_loading: token,
         zones_open?: true,
         counting_form: nil,
         counting_rule: nil
     })
     |> start_async({:zones, id, token}, fn -> DetectionZones.get_zone_set(id) end)}
  end

  defp advance_zone_revision(%{conflict?: false, base: %{revision: revision}} = editor, saved)
       when revision == saved.revision - 1,
       do: %{editor | base: saved}

  defp advance_zone_revision(editor, _saved) do
    %{
      editor
      | conflict?: true,
        message:
          "La configuración compartida cambió. Tu borrador se conserva; recarga antes de guardar."
    }
  end

  defp edit_zones(socket, id, fun) do
    case Map.fetch(socket.assigns.selected, id) do
      {:ok, %{zones_open?: true, zones_loading: nil, zones_editor: editor} = card}
      when not is_nil(editor) ->
        {:noreply, put_card(socket, %{card | zones_editor: fun.(editor)})}

      _ ->
        {:noreply, camera_error(socket)}
    end
  end

  defp edit_zone(socket, id, key, fun) do
    edit_zones(socket, id, fn editor ->
      if Enum.any?(editor.entries, &(&1.key == key)), do: fun.(editor), else: editor
    end)
  end

  defp subscribe(false, _visitor_access?), do: :ok

  defp subscribe(true, true) do
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_status")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "camera_catalog")
    Process.send_after(self(), :counting_status, 2_000)
  end

  defp subscribe(true, false), do: Phoenix.PubSub.subscribe(Sentinel.PubSub, "camera_catalog")

  defp refresh_counting(id) do
    send_update(CountingStatusComponent, id: "counting-indicators-#{id}", camera_id: id)
  end

  defp area_processing_form(set) do
    set
    |> DetectionZones.ZoneSet.capture_changeset(%{})
    |> to_form(as: :area_processing, id: "area-processing-#{set.camera_id}")
  end

  defp put_counting_form(socket, card, changeset) do
    card =
      Map.merge(card, %{
        counting_form: to_form(changeset, as: :rule, id: "counting-rule-#{card.id}"),
        counting_rule: Ecto.Changeset.apply_changes(changeset)
      })

    put_card(socket, card)
  end

  defp update_player(socket, id, quality, retry?) do
    with {:ok, card} <- Map.fetch(socket.assigns.selected, id),
         {:ok, url} <- Monitoring.player_url(id, quality, card.engine) do
      cond do
        retry? and card.engine != "off" -> Monitoring.retry_detector(id, quality, card.engine)
        true -> nil
      end

      cond do
        retry? or card.quality != quality ->
          card = %{card | quality: quality, url: url, generation: card.generation + 1}
          {:noreply, put_card(socket, card)}

        true ->
          {:noreply, socket}
      end
    else
      _ -> {:noreply, camera_error(socket)}
    end
  end

  defp put_card(socket, card) do
    card =
      card
      |> Map.put(:form, to_form(%{"value" => card.quality}, as: :quality))
      |> Map.put(:detection_form, to_form(%{"engine" => card.engine}, as: :detection))

    selected = Map.put(socket.assigns.selected, card.id, card)

    socket
    |> assign(selected: selected, camera_count: map_size(selected))
    |> stream_insert(:cameras, card)
  end

  defp detector_status_url(%{engine: "off"}), do: nil

  defp detector_status_url(camera),
    do: "/hls/#{camera.id}/#{camera.quality}/#{camera.engine}/status"

  defp camera_error(socket) do
    put_flash(
      socket,
      :error,
      "No se pudo abrir esa cámara. Revisa la selección y la configuración HLS."
    )
  end
end
