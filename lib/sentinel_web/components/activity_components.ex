defmodule SentinelWeb.ActivityComponents do
  @moduledoc "Bounded presentation components for daily activity; no data queries."
  use SentinelWeb, :html

  attr :totals, :map, required: true

  def metrics(assigns) do
    assigns =
      assign(assigns, :metrics, [
        {"entries", "Entradas", "hero-arrow-down-left"},
        {"exits", "Salidas", "hero-arrow-up-right"},
        {"crossings", "Cruces", "hero-arrows-right-left"},
        {"episodes", "Episodios iniciados", "hero-square-3-stack-3d"},
        {"captures", "Capturas de áreas", "hero-photo"},
        {"cameras", "Cámaras con actividad", "hero-video-camera"}
      ])

    ~H"""
    <section
      id="dashboard-metrics"
      class="grid grid-cols-2 gap-3 md:grid-cols-3 xl:grid-cols-6"
      aria-label="Cifras del día"
    >
      <div
        :for={{key, label, icon} <- @metrics}
        id={"metric-#{key}"}
        class="rounded-2xl border border-white/10 bg-slate-900 p-5"
      >
        <.icon name={icon} class="mb-4 size-5 text-teal-300" />
        <p class="text-3xl font-semibold tabular-nums tracking-tight">{@totals[key]}</p>
        <h2 class="mt-2 text-xs leading-5 text-slate-300">{label}</h2>
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :bins, :list, required: true
  attr :first, :string, required: true
  attr :second, :string, required: true
  attr :first_label, :string, required: true
  attr :second_label, :string, required: true

  def chart(assigns) do
    assigns =
      assign(
        assigns,
        :maximum,
        Enum.reduce(assigns.bins, 1, fn b, acc ->
          max(acc, b[assigns.first] + b[assigns.second])
        end)
      )

    ~H"""
    <section id={@id} class="min-w-0 rounded-2xl border border-white/10 bg-slate-900 p-5">
      <h2 class="font-semibold">{@title}</h2>
      <p class="mt-2 text-xs text-slate-300">Fotos o eventos por hora · CST · máximo {@maximum}</p>
      <div
        class="mt-5 flex h-40 items-end gap-1 border-b border-slate-600"
        role="img"
        aria-label={"#{@title}. Valores en la tabla siguiente."}
      >
        <div
          :for={b <- @bins}
          class={["flex h-full min-w-0 flex-1 flex-col justify-end", !b["observed"] && "opacity-25"]}
          title={"#{b["hour"]}:00 · #{@first_label}: #{b[@first]} · #{@second_label}: #{b[@second]}#{if !b["observed"], do: " · futura", else: ""}"}
        >
          <div class="bg-amber-300" style={"height: #{b[@second] * 100 / @maximum}%"}></div>
          <div class="bg-teal-300" style={"height: #{b[@first] * 100 / @maximum}%"}></div>
        </div>
      </div>
      <div class="mt-2 flex justify-between text-xs text-slate-400">
        <span>00 h</span><span>06 h</span><span>12 h</span><span>18 h</span><span>24 h</span>
      </div>
      <p class="mt-4 flex flex-wrap gap-4 text-xs">
        <span><span class="mr-1 inline-block size-2 bg-teal-300"></span>{@first_label}</span><span><span class="mr-1 inline-block size-2 bg-amber-300"></span>{@second_label}</span><span class="text-slate-400">Tenue: hora futura</span>
      </p>
      <details class="mt-4 text-xs text-slate-300">
        <summary class="cursor-pointer rounded focus-visible:outline-2 focus-visible:outline-teal-300">
          Ver tabla de 24 horas
        </summary>
        <table id={@id <> "-table"} class="mt-3 w-full text-left tabular-nums">
          <caption class="sr-only">{@title}, valores horarios</caption>
          <thead>
            <tr>
              <th scope="col">Hora CST</th><th scope="col">{@first_label}</th><th scope="col">
                {@second_label}
              </th><th scope="col">Observación</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={b <- @bins}>
              <th scope="row">{b["hour"]}:00</th><td>{b[@first]}</td><td>{b[@second]}</td><td>
                {if b["observed"], do: "Observada", else: "Futura"}
              </td>
            </tr>
          </tbody>
        </table>
      </details>
    </section>
    """
  end

  attr :sample, :map, required: true
  attr :kind, :atom, required: true

  def sample(assigns) do
    s = assigns.sample
    image_id = if assigns.kind == :crossing, do: to_string(s["event_id"]), else: area_id(s)
    base = if assigns.kind == :crossing, do: "/visitors/events/", else: "/area-captures/"
    assigns = assign(assigns, href: base <> image_id, image_url: base <> image_id <> "/snapshot")

    ~H"""
    <.link
      id={"open-#{@sample["id"]}"}
      navigate={@href}
      class="block overflow-hidden rounded-xl border border-white/10 bg-slate-900 transition hover:border-teal-300/60 focus-visible:outline-2 focus-visible:outline-teal-300"
    >
      <div
        id={"snapshot-#{@sample["id"]}"}
        phx-hook="SnapshotImage"
        phx-update="ignore"
        class="relative aspect-video bg-black"
      >
        <p
          data-image-status
          role="status"
          class="absolute inset-0 flex items-center justify-center text-xs text-slate-400"
        >
          Cargando imagen…
        </p>
        <img
          src={@image_url}
          width="640"
          height="360"
          loading="lazy"
          alt={"Captura de #{@sample["label"]}"}
          class="relative h-full w-full object-contain"
        />
      </div>
      <div class="space-y-1 p-3 text-xs text-slate-300">
        <h3 class="font-semibold text-white">{@sample["label"]}</h3>
        <p>{format_time(@sample["captured_at"])} CST</p>
        <%= if @kind == :crossing do %>
          <p>Cruce · {if @sample["direction"] == "entry", do: "Entrada", else: "Salida"}</p>
          <p :if={@sample["late"]} class="text-amber-200">
            Foto recibida después del cruce · cruce {format_time(@sample["crossed_at"])}
          </p>
        <% else %>
          <p>
            Área · {@sample["zone_name"]} · {if @sample["origin"] == "initial",
              do: "Inicial",
              else: "Adicional"}
          </p>
          <p>
            Observación: {Enum.map_join(Enum.sort(@sample["counts"]), " · ", fn {k, v} ->
              "#{if k == "0", do: "Personas", else: "Clase #{k}"}: #{v}"
            end)}
          </p>
        <% end %>
      </div>
    </.link>
    """
  end

  defp area_id(%{"episode_id" => e, "image_id" => 0}), do: to_string(e)
  defp area_id(%{"episode_id" => e, "image_id" => i}), do: "#{e}-#{i}"

  def format_time(nil), do: "—"

  def format_time(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, naive} ->
        naive |> DateTime.from_naive!("Etc/UTC") |> Sentinel.LocalTime.format()

      _ ->
        case DateTime.from_iso8601(value) do
          {:ok, time, _} -> Sentinel.LocalTime.format(time)
          _ -> "—"
        end
    end
  end
end
