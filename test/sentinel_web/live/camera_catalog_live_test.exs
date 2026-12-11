defmodule SentinelWeb.CameraCatalogLiveTest do
  use SentinelWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  alias Sentinel.Repo
  alias Sentinel.Monitoring.{Camera, CameraSource}

  test "counting state labels separate disabled, offline, capacity and no events" do
    assert SentinelWeb.CameraCatalogLive.counting_text(%{counting_enabled: false}) ==
             "Deshabilitado"

    assert SentinelWeb.CameraCatalogLive.counting_text(%{
             counting_enabled: true,
             counting_status: :error
           }) == "Sin conexión"

    assert SentinelWeb.CameraCatalogLive.counting_text(%{
             counting_enabled: true,
             counting_status: :capacity
           }) == "Sin capacidad"

    assert SentinelWeb.CameraCatalogLive.counting_text(%{
             counting_enabled: true,
             counting_status: :active,
             last_capture: nil
           }) == "Contando, sin eventos registrados"
  end

  test "catalog is local-only and never renders saved RTSP credentials", %{conn: conn} do
    camera = Repo.insert!(%Camera{id: "division-1", branch: "División", label: "Cámara 1"})

    Repo.insert!(
      CameraSource.changeset(%CameraSource{camera_id: camera.id}, %{
        quality: "principal",
        url: "rtsp://user:secret@example.test/main"
      }),
      log: false
    )

    {:ok, view, html} = live(conn, ~p"/cameras/catalog")
    refute has_element?(view, "#camera-catalog-form")
    view |> element("#edit-camera-division-1") |> render_click()
    assert has_element?(view, "#camera-catalog-form input[type=password]")
    assert html =~ "Principal configurada"
    refute html =~ "secret"
    refute html =~ "example.test"

    view
    |> form("#camera-catalog-form", camera: %{label: "Entrada actualizada"})
    |> render_submit()

    refute has_element?(view, "#camera-editor")
    assert Repo.get!(Camera, camera.id).branch == "División"

    assert Repo.get_by!(CameraSource, camera_id: camera.id).url ==
             "rtsp://user:secret@example.test/main"

    remote_conn = %{conn | remote_ip: {203, 0, 113, 5}}
    assert %{status: 403} = get(remote_conn, ~p"/cameras/catalog")
  end

  test "catalog creates, edits, archives and restores a channel", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/cameras/catalog")

    view |> element("#new-camera") |> render_click()

    view
    |> form("#camera-catalog-form",
      camera: %{id: "division-1", branch: "División", label: "Cámara 1"}
    )
    |> render_submit()

    assert has_element?(view, "#catalog-camera-division-1", "Cámara 1")
    view |> element("#edit-camera-division-1") |> render_click()

    view
    |> form("#camera-catalog-form", camera: %{label: "Entrada", color: "rose"})
    |> render_submit()

    refute has_element?(view, "#camera-catalog-form")
    assert Repo.get!(Camera, "division-1").label == "Entrada"
    assert has_element?(view, "#catalog-camera-division-1 [style*='#fb7185']")

    assert has_element?(
             view,
             "#catalog-camera-division-1 button[phx-click=archive][data-confirm]"
           )

    view |> element("button[phx-click=archive][phx-value-id=division-1]") |> render_click()
    assert Repo.get!(Camera, "division-1").archived_at
    view |> element("button[phx-click=restore][phx-value-id=division-1]") |> render_click()
    assert has_element?(view, "#edit-camera-division-1")
    assert is_nil(Repo.get!(Camera, "division-1").archived_at)
  end

  test "switching edit targets loads each saved branch and preserves it on save", %{conn: conn} do
    Repo.insert!(%Camera{id: "division-1", branch: "División", label: "Entrada"})
    Repo.insert!(%Camera{id: "lavirgen-1", branch: "La Virgen", label: "Entrada"})

    {:ok, view, _} = live(conn, ~p"/cameras/catalog")
    assert has_element?(view, "#catalog-branch-division-1", "División")
    assert has_element?(view, "#catalog-branch-lavirgen-1", "La Virgen")

    view |> element("#edit-camera-division-1") |> render_click()
    assert has_element?(view, "#camera-catalog-heading[tabindex='-1']", "Editar canal")
    assert has_element?(view, "#catalog-camera-branch[value='División']")

    view |> element("#edit-camera-lavirgen-1") |> render_click()
    assert has_element?(view, "#catalog-camera-branch[value='La Virgen']")

    view
    |> form("#camera-catalog-form", camera: %{label: "Entrada norte"})
    |> render_submit()

    assert %{branch: "La Virgen", label: "Entrada norte"} = Repo.get!(Camera, "lavirgen-1")
  end

  test "cancel discards a new channel and invalid saves keep the editor open", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/cameras/catalog")
    refute has_element?(view, "#camera-editor")
    view |> element("#new-camera") |> render_click()
    assert has_element?(view, "dialog#camera-editor[aria-labelledby=camera-catalog-heading]")

    view
    |> form("#camera-catalog-form",
      camera: %{id: "unsaved", branch: "Sucursal", label: "Borrador"}
    )
    |> render_change()

    view |> element("#cancel-camera") |> render_click()
    refute has_element?(view, "#camera-catalog-form")
    refute Repo.get(Camera, "unsaved")
    view |> element("#new-camera") |> render_click()
    refute has_element?(view, "#camera-catalog-form input[value=Borrador]")

    view
    |> form("#camera-catalog-form", camera: %{id: "", branch: "", label: ""})
    |> render_submit()

    assert has_element?(view, "#camera-editor #camera-catalog-form")
    assert has_element?(view, "#camera-catalog-form p", "can't be blank")
  end

  test "catalog shows persisted latest capture per channel", %{conn: conn} do
    Repo.insert!(%Camera{id: "division-1", branch: "División", label: "Cámara 1"})
    {:ok, view, _html} = live(conn, ~p"/cameras/catalog")
    assert has_element?(view, "#catalog-camera-division-1", "Sin captura persistida")
    view |> element("#edit-camera-division-1") |> render_click()

    view
    |> form("#camera-catalog-form", camera: %{label: "Edición sin guardar"})
    |> render_change()

    attrs = %{
      camera_id: "division-1",
      rule_revision: 1,
      crossed_at: ~U[2026-11-19 12:00:00.000000Z],
      direction: "entry",
      tracking_session_id: "catalog",
      track_id: 1,
      crossing_number: 1,
      confidence: 0.9,
      bbox: %{},
      snapshot_key: "catalog-snapshot",
      dedupe_key: "catalog-event",
      snapshot_received_at: ~U[2026-11-19 12:00:05.000000Z],
      snapshot_quality: "primary",
      snapshot_width: 1920,
      snapshot_height: 1080
    }

    assert {:ok, event, :inserted} = Sentinel.VisitorCounting.create_event(attrs)
    Phoenix.PubSub.broadcast(Sentinel.PubSub, "visitor_events", {:passage_saved, event.id})
    assert has_element?(view, "#camera-catalog-form input[value='Edición sin guardar']")
    assert has_element?(view, "#catalog-camera-division-1 .rounded-full", "Deshabilitado")
    assert has_element?(view, "#catalog-camera-division-1 time[title$='06:00:05 CST']")
    expected = Sentinel.LocalTime.relative(event.snapshot_received_at, DateTime.utc_now())
    assert has_element?(view, "#catalog-camera-division-1 time", expected)
  end

  test "catalog summarizes each processor and links to camera configuration without area controls",
       %{conn: conn} do
    camera = Repo.insert!(%Camera{id: "area-ui", branch: "Sucursal", label: "Acceso"})

    set =
      Sentinel.AreaCaptureFixtures.enabled_area_fixture(camera.id, %{capture_engine: "python"})

    episode =
      Sentinel.AreaCaptureFixtures.episode_fixture(%{
        camera_id: camera.id,
        zone_id: hd(set.zones).id
      })

    {:ok, _} =
      Sentinel.VisitorCounting.configure_rule(camera.id, %{enabled: true, engine: "elixir"})

    {:ok, view, _} = live(conn, ~p"/cameras/catalog")
    assert has_element?(view, "#catalog-crossings-area-ui", "Elixir · ONNX")
    assert has_element?(view, "#catalog-areas-area-ui", "Python · YOLO")

    assert has_element?(
             view,
             "#catalog-areas-area-ui time[datetime='#{DateTime.to_iso8601(episode.started_at)}']"
           )

    refute has_element?(view, "#catalog-crossings-area-ui time")
    refute has_element?(view, "#area-processing-area-ui")
    refute has_element?(view, "#save-area-processing-area-ui")

    assert has_element?(
             view,
             "#catalog-configure-processing-area-ui[href='/cameras?camera_id=area-ui']"
           )

    # The old catalog mutation must no longer change processing settings.
    render_hook(view, "save_area_processing", %{
      id: camera.id,
      area_processing: %{capture_enabled: false}
    })

    assert Sentinel.DetectionZones.get_zone_set(camera.id).capture_enabled
  end

  test "retention notification refreshes without crashing catalog", %{conn: conn} do
    {:ok, view, _} = live(conn, "/cameras/catalog")
    send(view.pid, :passages_pruned)
    render(view)
    assert has_element?(view, "#catalog-processing-summary")
  end
end
