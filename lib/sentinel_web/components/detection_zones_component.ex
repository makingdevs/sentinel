defmodule SentinelWeb.DetectionZonesComponent do
  @moduledoc false
  use SentinelWeb, :html
  attr :camera, :map, required: true

  def panel(assigns) do
    ~H"""
    <section id={"zones-panel-#{@camera.id}"} class="mt-4 space-y-4 border-t border-white/10 pt-4">
      <p :if={@camera.zones_loading} role="status" class="text-sm text-teal-300">Cargando áreas…</p>
      <div :if={@camera.zones_editor && !@camera.zones_loading}>
        <p class="text-sm font-medium text-slate-200">Áreas de presencia</p>
        <p class="mt-2 text-xs leading-5 text-slate-400">
          Hasta 8 áreas, 3–12 vértices. Se evalúa el centro de cada caja, incluido el borde.
          El overlay muestra la presencia del video. Para guardar episodios continuamente, habilita aquí el procesamiento de áreas sin espectadores.
        </p>
        <p
          :if={@camera.engine == "off"}
          id={"zones-engine-off-#{@camera.id}"}
          class="mt-2 text-xs text-amber-300"
        >
          Activa la detección del reproductor para ver el overlay. El procesamiento de áreas en segundo plano se configura aquí y usa su propio motor.
        </p>
        <p
          id={"zones-status-#{@camera.id}"}
          role="status"
          aria-live="polite"
          class="my-3 text-xs text-teal-200"
        >
          {@camera.zones_editor.message}
        </p>
        <p class="hidden rounded-lg bg-amber-300/10 p-3 text-xs text-amber-200 [.phx-disconnected_&]:block">
          Conexión perdida. Los cambios pendientes aún no se han guardado.
        </p>
        <div class="space-y-3">
          <div
            :for={item <- @camera.zones_editor.entries}
            :key={item.key}
            id={"zone-entry-#{item.key}"}
            class={[
              "rounded-xl border bg-slate-950/60 p-3 transition",
              if(@camera.zones_editor.selected == item.key,
                do: "border-teal-300/60",
                else: "border-white/10"
              )
            ]}
          >
            <div class="mb-3 flex items-center justify-between gap-2">
              <button
                id={"select-zone-#{item.key}"}
                type="button"
                phx-click="select-zone"
                phx-value-id={@camera.id}
                phx-value-key={item.key}
                aria-pressed={@camera.zones_editor.selected == item.key}
                class="rounded-lg px-2 py-1 text-xs text-teal-300 transition hover:bg-teal-300/10"
              >
                Dibujar / seleccionar
              </button>
              <button
                id={"delete-zone-#{item.key}"}
                type="button"
                phx-click="delete-zone"
                phx-value-id={@camera.id}
                phx-value-key={item.key}
                class="rounded-lg p-2 text-slate-400 transition hover:text-rose-300"
                aria-label="Eliminar área del borrador"
              >
                <.icon name="hero-trash" class="size-4" />
              </button>
            </div>
            <.form
              for={item.form}
              id={"zone-#{item.key}"}
              phx-change="validate-zone"
              phx-submit="validate-zone"
              phx-value-id={@camera.id}
              phx-value-key={item.key}
              class="space-y-3"
            >
              <.input
                field={item.form[:name]}
                label="Nombre"
                maxlength="60"
                phx-debounce="blur"
                class="mt-1 block w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-slate-100 focus:border-teal-300"
              />
              <div class="grid grid-cols-2 gap-3">
                <.input type="hidden" name="zone[classes][]" value="" />
                <.input
                  field={item.form[:classes]}
                  type="select"
                  label="Clases (selección múltiple)"
                  multiple
                  options={[{"Persona", 0}, {"Auto", 2}]}
                  class="mt-1 block w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-slate-100"
                />
                <.input
                  field={item.form[:confidence]}
                  type="number"
                  label="Confianza mínima"
                  min="0.35"
                  max="1"
                  step="0.01"
                  phx-debounce="blur"
                  class="mt-1 block w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-slate-100"
                />
              </div>
              <.input
                field={item.form[:enabled]}
                type="checkbox"
                label="Área habilitada"
                class="size-4 rounded border-slate-600 accent-teal-300"
              />
              <details>
                <summary class="cursor-pointer text-xs text-slate-400">
                  Coordenadas accesibles · de 0 a 1
                </summary>
                <div class="mt-3 space-y-2">
                  <div
                    :for={{point, index} <- Enum.with_index(item.params["vertices"])}
                    :key={index}
                    class="grid grid-cols-2 gap-2"
                  >
                    <.input
                      :for={axis <- ~w(x y)}
                      type="number"
                      id={"vertex-#{item.key}-#{index}-#{axis}"}
                      name={"zone[vertices][#{index}][#{axis}]"}
                      value={point[axis]}
                      label={"Vértice #{index + 1} · #{String.upcase(axis)}"}
                      min="0"
                      max="1"
                      step="0.001"
                      phx-debounce="blur"
                      class="mt-1 block w-full rounded-lg border border-slate-700 bg-slate-950 px-2 py-2 text-xs text-slate-100"
                    />
                  </div>
                </div>
              </details>
              <p
                :if={item.form[:vertices].errors != []}
                id={"zone-geometry-error-#{item.key}"}
                class="text-xs text-rose-300"
              >
                Usa un polígono simple de 3–12 vértices distintos, sin cruces.
              </p>
            </.form>
            <div class="mt-3 flex flex-wrap gap-2">
              <button
                id={"add-point-#{item.key}"}
                type="button"
                phx-click="zone-add-point"
                phx-value-id={@camera.id}
                phx-value-key={item.key}
                disabled={length(item.params["vertices"]) >= 12}
                class="rounded-lg px-2 py-2 text-xs text-slate-300 hover:bg-white/5 disabled:opacity-40"
              >Añadir vértice numérico</button>
              <button
                id={"undo-zone-#{item.key}"}
                type="button"
                phx-click="zone-undo"
                phx-value-id={@camera.id}
                phx-value-key={item.key}
                class="rounded-lg px-2 py-2 text-xs text-slate-300 hover:bg-white/5"
              >Deshacer último punto</button>
            </div>
          </div>
        </div>
        <div class="mt-4 flex flex-wrap gap-2">
          <button
            id={"add-zone-#{@camera.id}"}
            type="button"
            phx-click="add-zone"
            phx-value-id={@camera.id}
            disabled={length(@camera.zones_editor.entries) >= 8}
            class="rounded-lg border border-teal-300/30 px-3 py-2 text-sm text-teal-300 transition hover:bg-teal-300/10 disabled:opacity-40"
          >Añadir área</button>
          <button
            id={"save-zones-#{@camera.id}"}
            type="button"
            phx-click="save-zones"
            phx-value-id={@camera.id}
            disabled={@camera.zones_editor.conflict?}
            phx-disable-with="Guardando…"
            class="rounded-lg bg-teal-300 px-3 py-2 text-sm font-semibold text-slate-950 transition hover:bg-teal-200 disabled:opacity-40"
          >Guardar áreas</button>
          <button
            :if={@camera.zones_editor.conflict?}
            id={"reload-zones-#{@camera.id}"}
            type="button"
            phx-click="reload-zones"
            phx-value-id={@camera.id}
            class="rounded-lg px-3 py-2 text-sm text-amber-300 hover:bg-amber-300/10"
          >Descartar borrador y recargar</button>
        </div>
        <.form
          :if={@camera.area_processing_form}
          for={@camera.area_processing_form}
          id={"area-processing-#{@camera.id}"}
          phx-submit="save-area-processing"
          phx-value-id={@camera.id}
          class="mt-5 space-y-4 rounded-xl border border-teal-300/20 bg-teal-300/5 p-4"
        >
          <div>
            <h3 class="text-sm font-medium text-teal-100">Procesamiento continuo de áreas</h3>
            <p class="mt-1 text-xs leading-5 text-slate-400">
              Guarda primero las áreas dibujadas. Este proceso usa el canal secundario y continúa aunque cierres las pantallas; es independiente del conteo de cruces y del motor del reproductor.
            </p>
          </div>
          <.input
            field={@camera.area_processing_form[:capture_enabled]}
            type="checkbox"
            label="Procesar áreas sin espectadores"
            class="size-4 rounded border-slate-600 accent-teal-300"
          />
          <.input
            field={@camera.area_processing_form[:capture_engine]}
            type="select"
            label="Motor de áreas"
            options={[{"Elixir · ONNX", "elixir"}, {"Python · YOLO", "python"}]}
            class="mt-1 block w-full rounded-lg border border-slate-700 bg-slate-950 px-3 py-2 text-sm text-slate-100"
          />
          <button
            id={"save-area-processing-#{@camera.id}"}
            phx-disable-with="Guardando…"
            class="rounded-lg bg-teal-300 px-4 py-2 text-sm font-semibold text-slate-950 transition hover:bg-teal-200"
          >Guardar procesamiento de áreas</button>
        </.form>
      </div>
      <button
        id={"close-zones-#{@camera.id}"}
        type="button"
        phx-click="close-zones"
        phx-value-id={@camera.id}
        class="rounded-lg px-3 py-2 text-sm text-slate-400 transition hover:text-white"
      >Cancelar / cerrar áreas</button>
    </section>
    """
  end
end
