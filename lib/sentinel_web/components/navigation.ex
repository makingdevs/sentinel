defmodule SentinelWeb.Navigation do
  @moduledoc "Canonical product destinations, filtered by server-authorized access."
  use SentinelWeb, :html

  @destinations [
    %{key: "home", group: "General", label: "Inicio", path: "/", icon: "hero-home", local: false},
    %{
      key: "dashboard",
      group: "General",
      label: "Actividad global",
      path: "/dashboard",
      icon: "hero-chart-bar",
      local: true
    },
    %{
      key: "operations",
      group: "General",
      label: "Reporte operativo",
      path: "/reports/operations",
      icon: "hero-document-chart-bar",
      local: true
    },
    %{
      key: "cameras",
      group: "Monitoreo",
      label: "Cámaras",
      path: "/cameras",
      icon: "hero-video-camera",
      local: false
    },
    %{
      key: "visitors",
      group: "Historiales",
      label: "Historial de cruces",
      path: "/visitors",
      icon: "hero-arrows-right-left",
      local: true
    },
    %{
      key: "areas",
      group: "Historiales",
      label: "Capturas por área",
      path: "/area-captures",
      icon: "hero-square-3-stack-3d",
      local: true
    },
    %{
      key: "catalog",
      group: "Administración",
      label: "Administrar canales",
      path: "/cameras/catalog",
      icon: "hero-adjustments-horizontal",
      local: true
    }
  ]

  def destinations(visitor_access? \\ false) do
    Enum.filter(@destinations, &(not &1.local or visitor_access? == true))
  end

  def label(key), do: Enum.find(@destinations, hd(@destinations), &(&1.key == key)).label

  attr :id, :string, required: true
  attr :active_page, :string, default: "home"
  attr :visitor_access?, :boolean, default: false

  def menu(assigns) do
    assigns =
      assign(assigns, :groups, Enum.chunk_by(destinations(assigns.visitor_access?), & &1.group))

    ~H"""
    <nav id={@id} aria-label="Menú principal" class="space-y-7">
      <section :for={group <- @groups} :key={hd(group).group}>
        <h2 class="mb-2 px-3 text-[11px] font-semibold uppercase tracking-[0.18em] text-slate-500">
          {hd(group).group}
        </h2>
        <ul class="space-y-1">
          <li :for={item <- group} :key={item.key}>
            <.link
              id={"#{@id}-#{item.key}"}
              href={if item.key == "home", do: item.path}
              navigate={if item.key != "home", do: item.path}
              aria-current={if @active_page == item.key, do: "page"}
              class={[
                "flex items-center gap-3 rounded-xl px-3 py-3 text-sm font-medium transition focus-visible:outline-2 focus-visible:outline-teal-300",
                if(@active_page == item.key,
                  do: "bg-teal-300/10 text-teal-200 ring-1 ring-inset ring-teal-300/20",
                  else: "text-slate-400 hover:bg-white/5 hover:text-white"
                )
              ]}
            >
              <.icon name={item.icon} class="size-5 shrink-0" />
              {item.label}
            </.link>
          </li>
        </ul>
      </section>
    </nav>
    """
  end
end
