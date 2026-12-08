defmodule SentinelWeb.DetectionZonesTest do
  use SentinelWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Sentinel.MonitoringFixtures
  alias Sentinel.DetectionZones

  setup do
    camera_catalog_fixture()
    :ok
  end

  defp add(view, id) do
    view |> form("#camera-selection-form", selection: %{camera_id: id}) |> render_submit()
  end

  defp open(view, id) do
    view |> element("#configure-zones-#{id}") |> render_click()
    render_async(view)
  end

  defp new_area(view, id) do
    view |> element("#add-zone-#{id}") |> render_click()
    assert has_element?(view, "#zones-panel-#{id}")
    html = view |> render() |> LazyHTML.from_fragment()

    [key] =
      html
      |> LazyHTML.query("#zones-panel-#{id} [phx-click=select-zone]")
      |> LazyHTML.attribute("phx-value-key")

    render_hook(view, "zone-geometry", %{
      id: id,
      key: key,
      vertices: [%{x: 0.1, y: 0.1}, %{x: 0.9, y: 0.1}, %{x: 0.5, y: 0.9}]
    })

    key
  end

  test "async editor saves, validates and cancels without replacing the player", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/cameras")
    add(view, "division-1")
    open(view, "division-1")
    assert has_element?(view, "#zones-engine-off-division-1")
    key = new_area(view, "division-1")

    assert has_element?(
             view,
             "#zones-overlay-division-1-secundaria-0[phx-hook=DetectionZones][phx-update=ignore]"
           )

    view
    |> form("#zone-#{key}", zone: %{name: "Acceso", confidence: "0.75", classes: ["0", "2"]})
    |> render_change()

    view |> element("#save-zones-division-1") |> render_click()
    saved = DetectionZones.get_zone_set("division-1")
    assert [%{name: "Acceso", confidence: 0.75, classes: [0, 2]}] = saved.zones
    assert has_element?(view, "#player-division-1-secundaria-0")
    view |> form("#zone-#{hd(saved.zones).id}", zone: %{confidence: "0.1"}) |> render_change()
    view |> element("#save-zones-division-1") |> render_click()
    assert DetectionZones.get_zone_set("division-1").revision == saved.revision
    assert has_element?(view, "#zone-#{hd(saved.zones).id}_confidence[value='0.1']")
    send(view.pid, {:camera_changed, "division-1"})
    assert has_element?(view, "#zone-#{hd(saved.zones).id}_confidence[value='0.1']")
    view |> element("#close-zones-division-1") |> render_click()
    refute has_element?(view, "#zones-panel-division-1")
    assert has_element?(view, "#player-division-1-secundaria-0")
  end

  test "spectators keep independent drafts and explicit reload resolves conflicts", %{conn: conn} do
    {:ok, first, _} = live(conn, ~p"/cameras")
    {:ok, second, _} = live(conn, ~p"/cameras")

    for view <- [first, second] do
      add(view, "division-1")
      open(view, "division-1")
      new_area(view, "division-1")
    end

    first |> element("#save-zones-division-1") |> render_click()
    # A synchronous message barrier ensures queued PubSub is consumed.
    render(second)
    assert has_element?(second, "#save-zones-division-1[disabled]")
    assert has_element?(second, "#reload-zones-division-1")
    assert has_element?(second, "#zones-panel-division-1 [id^=zone-entry-]")
    second |> element("#reload-zones-division-1") |> render_click()
    render_async(second)
    refute has_element?(second, "#save-zones-division-1[disabled]")
  end

  test "cameras and editor modes are isolated; forged area IDs are ignored", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/cameras")

    for id <- ["division-1", "division-2"] do
      add(view, id)
      open(view, id)
    end

    key = new_area(view, "division-1")
    render_hook(view, "delete-zone", %{id: "division-2", key: key})
    assert has_element?(view, "#zone-entry-#{key}")
    view |> element("#configure-counting-division-1") |> render_click()
    refute has_element?(view, "#zones-overlay-division-1-secundaria-0")
    open(view, "division-1")
    assert has_element?(view, "#zone-entry-#{key}")
    refute has_element?(view, "#calibration-division-1-secundaria-0")
    view |> element("#save-zones-division-1") |> render_click()
    assert length(DetectionZones.get_zone_set("division-1").zones) == 1
    assert DetectionZones.get_zone_set("division-2").zones == []
  end

  test "remote clients cannot forge any area mutation", %{conn: conn} do
    conn = put_private(conn, :live_view_connect_info, %{peer_data: %{address: {203, 0, 113, 1}}})
    {:ok, view, _} = live(%{conn | remote_ip: {203, 0, 113, 1}}, ~p"/cameras")
    add(view, "division-1")
    refute has_element?(view, "#configure-zones-division-1")

    for event <-
          ~w(configure-zones reload-zones close-zones add-zone select-zone delete-zone validate-zone zone-geometry zone-add-point zone-undo save-zones save-area-processing) do
      render_hook(view, event, %{
        id: "division-1",
        key: Ecto.UUID.generate(),
        zone: %{name: "forged"},
        area_processing: %{capture_enabled: true, capture_engine: "python"},
        vertices: []
      })
    end

    assert DetectionZones.get_zone_set("division-1").id == nil
    refute has_element?(view, "#zones-panel-division-1")
  end

  test "numeric vertices are editable; empty classes and malformed geometry do not crash or save",
       %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/cameras")
    add(view, "division-1")
    open(view, "division-1")
    key = new_area(view, "division-1")

    view
    |> form("#zone-#{key}", zone: %{vertices: %{"0" => %{x: "0.2", y: "0.3"}}})
    |> render_change()

    assert has_element?(view, "#vertex-#{key}-0-x[value='0.2']")
    render_hook(view, "zone-geometry", %{id: "division-1", key: key, vertices: [3, 4, 5]})
    assert has_element?(view, "#vertex-#{key}-0-x[value='0.2']")
    render_hook(view, "validate-zone", %{id: "division-1", key: key, zone: %{classes: [""]}})
    view |> element("#save-zones-division-1") |> render_click()
    assert DetectionZones.get_zone_set("division-1").id == nil
  end

  test "area processing is configured in cameras and preserves a polygon draft and the player", %{
    conn: conn
  } do
    set =
      Sentinel.AreaCaptureFixtures.enabled_area_fixture("division-1", %{capture_enabled: false})

    zone = hd(set.zones)
    {:ok, view, _} = live(conn, ~p"/cameras")
    add(view, "division-1")
    open(view, "division-1")
    assert has_element?(view, "#area-processing-division-1")
    view |> form("#zone-#{zone.id}", zone: %{name: "Nombre pendiente"}) |> render_change()

    view
    |> form("#area-processing-division-1",
      area_processing: %{capture_enabled: true, capture_engine: "python"}
    )
    |> render_submit()

    saved = DetectionZones.get_zone_set("division-1")
    assert saved.capture_enabled
    assert saved.capture_engine == "python"
    assert has_element?(view, "#zone-#{zone.id}_name[value='Nombre pendiente']")
    assert has_element?(view, "#area-processing-division-1 select option[value=python][selected]")
    refute has_element?(view, "#save-zones-division-1[disabled]")
    assert has_element?(view, "#player-division-1-secundaria-0")
    view |> element("#save-zones-division-1") |> render_click()
    assert hd(DetectionZones.get_zone_set("division-1").zones).name == "Nombre pendiente"

    view
    |> form("#area-processing-division-1", area_processing: %{capture_enabled: false})
    |> render_submit()

    refute DetectionZones.get_zone_set("division-1").capture_enabled
  end

  test "processing errors appear in the area panel and unselected cameras cannot be mutated", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, ~p"/cameras")

    render_hook(view, "save-area-processing", %{
      id: "division-2",
      area_processing: %{capture_enabled: true}
    })

    assert DetectionZones.get_zone_set("division-2").id == nil
    add(view, "division-1")
    open(view, "division-1")

    view
    |> form("#area-processing-division-1", area_processing: %{capture_enabled: true})
    |> render_submit()

    assert has_element?(
             view,
             "#area-processing-division-1 p",
             "configura y habilita al menos un área"
           )

    refute DetectionZones.get_zone_set("division-1").capture_enabled
  end

  test "saving processing cannot authorize an outdated polygon draft to overwrite another editor",
       %{conn: conn} do
    set =
      Sentinel.AreaCaptureFixtures.enabled_area_fixture("division-1", %{capture_enabled: false})

    {:ok, view, _} = live(conn, ~p"/cameras")
    add(view, "division-1")
    open(view, "division-1")
    zone = hd(set.zones)
    params = DetectionZones.zone_params(zone) |> Map.put("name", "Guardado por otra sesión")

    {:ok, _} =
      DetectionZones.save_zone_set("division-1", set, %{
        "revision" => to_string(set.revision),
        "zones" => [params]
      })

    view
    |> form("#area-processing-division-1", area_processing: %{capture_enabled: true})
    |> render_submit()

    assert has_element?(view, "#save-zones-division-1[disabled]")
    assert hd(DetectionZones.get_zone_set("division-1").zones).name == "Guardado por otra sesión"
  end
end
