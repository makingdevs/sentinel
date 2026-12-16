defmodule SentinelWeb.ActivityComponents do
  @moduledoc "Bounded presentation components for daily activity; no data queries."
  use SentinelWeb, :html

  attr :totals, :map, required: true

  def metrics(assigns) do
    assigns =
      assign(assigns, :metrics, [
        {"crossings", "Cruces registrados", "hero-arrows-right-left"},
        {"captures", "Fotos de áreas", "hero-photo"}
      ])

    ~H"""
    <section
      id="dashboard-metrics"
      class="grid grid-cols-2 gap-3 "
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

  attr :unit, :string, default: "Eventos por hora"
  attr :operational, :boolean, default: false
  attr :detail_path, :string, default: nil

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
      <p class="mt-2 text-xs text-slate-300">{@unit} · CST · máximo {@maximum}</p>
      <p :if={@operational} class="mt-2 text-xs text-slate-400">
        08:00–21:00 CST; las demás horas están fuera de alcance. El rango suma por hora local.
      </p>
      <div
        class="mt-5 flex h-40 items-end gap-1 border-b border-slate-600"
        role="img"
        aria-label={"#{@title}. Valores en la tabla siguiente."}
      >
        <div
          :for={b <- @bins}
          class={[
            "relative flex h-full min-w-0 flex-1 flex-col justify-end",
            !b["observed"] && "opacity-25"
          ]}
          title={"#{b["hour"]}:00 · #{@first_label}: #{b[@first]} · #{@second_label}: #{b[@second]}#{if !b["observed"], do: " · futura o fuera de alcance", else: ""}"}
        >
          <.link
            :if={@detail_path}
            navigate={@detail_path <> "&hour=#{b["hour"]}"}
            class="absolute inset-0 rounded focus-visible:outline-2 focus-visible:outline-teal-200"
            aria-label={"Ver #{@unit} de #{b["hour"]}:00"}
          ><span class="sr-only">Ver detalle</span></.link>
          <div class="bg-amber-300" style={"height: #{b[@second] * 100 / @maximum}%"}></div>
          <div class="bg-teal-300" style={"height: #{b[@first] * 100 / @maximum}%"}></div>
        </div>
      </div>
      <div class="mt-2 flex justify-between text-xs text-slate-400">
        <span>00 h</span><span>06 h</span><span>12 h</span><span>18 h</span><span>24 h</span>
      </div>
      <p class="mt-4 flex flex-wrap gap-4 text-xs">
        <span><span class="mr-1 inline-block size-2 bg-teal-300"></span>{@first_label}</span><span><span class="mr-1 inline-block size-2 bg-amber-300"></span>{@second_label}</span><span class="text-slate-400">Tenue: futura o fuera de alcance</span>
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
                {if b["observed"],
                  do: "Transcurrida; cobertura no certificada",
                  else: "Futura o fuera de alcance"}
              </td>
            </tr>
          </tbody>
        </table>
      </details>
    </section>
    """
  end

  def format_time(nil), do: "—"

  def format_time(value) do
    case NaiveDateTime.from_iso8601(value) do
      {:ok, naive} ->
        naive |> DateTime.from_naive!("Etc/UTC") |> Sentinel.LocalTime.display()

      _ ->
        case DateTime.from_iso8601(value) do
          {:ok, time, _} -> Sentinel.LocalTime.display(time)
          _ -> "—"
        end
    end
  end
end
