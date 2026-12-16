defmodule SentinelWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use SentinelWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :active_page, :string, default: "home"
  attr :visitor_access?, :boolean, default: false
  attr :wide, :boolean, default: false

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <div id="app-shell" class="min-h-screen bg-slate-950 text-slate-100">
      <a
        href="#main-content"
        class="sr-only focus:not-sr-only focus:fixed focus:left-4 focus:top-4 focus:z-[100] focus:rounded-lg focus:bg-teal-300 focus:p-3 focus:text-slate-950"
      >Saltar al contenido</a>
      <aside
        class="fixed inset-y-0 left-0 hidden w-64 overflow-y-auto border-r border-white/10 bg-slate-950 p-5 lg:block"
        aria-label="Navegación de escritorio"
      >
        <a href="/" class="mb-10 block px-3 py-3 text-xl font-semibold tracking-tight text-white">Sentinel<span class="ml-2 text-teal-300">·</span></a>
        <SentinelWeb.Navigation.menu
          id="desktop-navigation"
          active_page={@active_page}
          visitor_access?={@visitor_access?}
        />
      </aside>
      <div class="min-w-0 lg:pl-64">
        <header class="flex items-center justify-between border-b border-white/10 px-4 py-4 lg:hidden">
          <span class="text-sm font-medium text-slate-300">{SentinelWeb.Navigation.label(@active_page)}</span>
          <button
            id="navigation-toggle"
            type="button"
            aria-controls="mobile-navigation-dialog"
            aria-expanded="false"
            phx-mounted={JS.ignore_attributes(["aria-expanded"])}
            data-navigation-open
            class="flex items-center gap-2 rounded-lg border border-white/10 px-3 py-2 text-sm text-teal-200"
          >
            <.icon name="hero-bars-3" class="size-5" /> Menú
          </button>
        </header>
        <dialog
          id="mobile-navigation-dialog"
          aria-labelledby="mobile-navigation-title"
          class="navigation-drawer m-0 h-dvh max-h-dvh w-72 max-w-[calc(100vw-2rem)] border-r border-white/10 bg-slate-950 p-5 text-slate-100"
          phx-mounted={JS.ignore_attributes(["open"])}
        >
          <div class="mb-8 flex items-center justify-between">
            <h2 id="mobile-navigation-title" class="text-xl font-semibold">Sentinel</h2>
            <button
              id="navigation-close"
              type="button"
              data-navigation-close
              aria-label="Cerrar menú"
              class="rounded-lg p-2 text-slate-400 hover:text-white"
            ><.icon name="hero-x-mark" class="size-5" /></button>
          </div>
          <SentinelWeb.Navigation.menu
            id="mobile-navigation"
            active_page={@active_page}
            visitor_access?={@visitor_access?}
          />
        </dialog>
        <main id="main-content" tabindex="-1" class="min-w-0">
          <div class={["mx-auto min-w-0 px-4 py-6 sm:px-8 lg:py-10", content_width(@wide)]}>
            {render_slot(@inner_block)}
          </div>
        </main>
      </div>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div
      id={@id}
      aria-live="polite"
      class="fixed right-4 top-4 z-50 grid max-w-[calc(100vw-2rem)] gap-3"
    >
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  defp content_width(true), do: "max-w-[1800px]"
  defp content_width(false), do: "max-w-5xl"
end
