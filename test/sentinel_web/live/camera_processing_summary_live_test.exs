defmodule SentinelWeb.CameraProcessingSummaryLiveTest do
  use SentinelWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Sentinel.MonitoringFixtures
  alias Sentinel.{DetectionZones, Monitoring, Repo, VisitorCounting}
  alias Sentinel.Monitoring.Camera

  setup do
    previous =
      for key <- [:area_captures, :visitor_counting],
          into: %{},
          do: {key, Application.get_env(:sentinel, key, [])}

    for {key, config} <- previous do
      Application.put_env(
        :sentinel,
        key,
        Keyword.put(config, :pipeline_module, Sentinel.TestMediaPipeline)
      )
    end

    Application.put_env(:sentinel, :media_test_owner, self())

    start_supervised!(
      {DynamicSupervisor, name: Sentinel.TestMediaSupervisor, strategy: :one_for_one}
    )

    on_exit(fn ->
      for {key, config} <- previous, do: Application.put_env(:sentinel, key, config)
      Application.delete_env(:sentinel, :media_test_owner)
    end)

    :ok
  end

  test "initial empty panel exposes all six counts", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/cameras/catalog")

    assert has_element?(
             view,
             "section#catalog-processing-summary[aria-labelledby=catalog-processing-enabled]"
           )

    assert has_element?(
             view,
             "#catalog-processing-enabled",
             "Sin cámaras con procesamiento habilitado"
           )

    for state <- ~w(active saturated error capacity loading pending) do
      assert_counts(view, state, 0, 0, 0)
    end
  end

  test "real processor events show partial activity without captures", %{conn: conn} do
    camera = Repo.insert!(%Camera{id: "summary", branch: "Sucursal", label: "Entrada"})
    camera_source_fixture(camera.id, "secundaria", "rtsp://example.test/shared")
    Sentinel.AreaCaptureFixtures.enabled_area_fixture(camera.id)
    {:ok, _} = VisitorCounting.configure_rule(camera.id, %{enabled: true})
    start_supervised!({Sentinel.AreaCaptures.Manager, []})
    start_supervised!({Sentinel.VisitorCounting.Manager, []})
    assert_receive {:media_started, area_pipeline, %{camera_id: "summary", owner: area_owner}}

    assert_receive {:media_started, crossing_pipeline,
                    %{rule: %{camera_id: "summary"}, owner: crossing_owner}}

    {:ok, view, _} = live(conn, ~p"/cameras/catalog")
    view |> element("#edit-camera-summary") |> render_click()

    view
    |> form("#camera-catalog-form", camera: %{label: "Borrador conservado"})
    |> render_change()

    send(area_owner, {:area_status, area_pipeline, :active})
    _ = :sys.get_state(area_owner)
    send(crossing_owner, {:analytics_status, crossing_pipeline, :saturated})
    _ = :sys.get_state(crossing_owner)
    _ = :sys.get_state(view.pid)
    assert_counts(view, "active", 1, 1, 0)
    assert_counts(view, "saturated", 1, 0, 1)
    assert has_element?(view, "#catalog-processing-enabled", "1 cámara")
    assert has_element?(view, "#camera-catalog-form input[value='Borrador conservado']")

    send(crossing_owner, {:analytics_status, crossing_pipeline, :active})
    _ = :sys.get_state(crossing_owner)
    _ = :sys.get_state(view.pid)
    assert_counts(view, "active", 1, 1, 1)
    assert_counts(view, "saturated", 0, 0, 0)
  end

  test "rule and area settings events, archive, restore and periodic fallback preserve drafts", %{
    conn: conn
  } do
    camera = Repo.insert!(%Camera{id: "summary", branch: "Sucursal", label: "Entrada"})
    Sentinel.AreaCaptureFixtures.enabled_area_fixture(camera.id)
    {:ok, _} = DetectionZones.configure_capture(camera.id, %{capture_enabled: false})
    {:ok, view, _} = live(conn, ~p"/cameras/catalog")
    view |> element("#edit-camera-summary") |> render_click()
    view |> form("#camera-catalog-form", camera: %{label: "Borrador"}) |> render_change()

    {:ok, _} = VisitorCounting.configure_rule(camera.id, %{enabled: true})
    _ = :sys.get_state(view.pid)
    assert_counts(view, "pending", 1, 0, 1)
    {:ok, _} = VisitorCounting.configure_rule(camera.id, %{enabled: false})
    _ = :sys.get_state(view.pid)
    assert_counts(view, "pending", 0, 0, 0)
    assert has_element?(view, "#catalog-processing-enabled", "Sin cámaras")

    {:ok, _} = DetectionZones.configure_capture(camera.id, %{capture_enabled: true})
    _ = :sys.get_state(view.pid)
    assert_counts(view, "pending", 1, 1, 0)
    {:ok, _} = Monitoring.archive_camera(camera.id)
    _ = :sys.get_state(view.pid)
    assert_counts(view, "pending", 0, 0, 0)
    {:ok, _} = Monitoring.restore_camera(camera.id)
    _ = :sys.get_state(view.pid)
    assert_counts(view, "pending", 0, 0, 0)
    {:ok, _} = DetectionZones.configure_capture(camera.id, %{capture_enabled: true})
    _ = :sys.get_state(view.pid)
    assert_counts(view, "pending", 1, 1, 0)
    {:ok, _} = DetectionZones.configure_capture(camera.id, %{capture_enabled: false})
    _ = :sys.get_state(view.pid)
    assert_counts(view, "pending", 0, 0, 0)

    # Persist without a broadcast so only the existing periodic message refreshes it.
    rule = VisitorCounting.get_rule(camera.id)
    rule |> Ecto.Changeset.change(enabled: true) |> Repo.update!()
    send(view.pid, :refresh_catalog)
    _ = :sys.get_state(view.pid)
    assert_counts(view, "pending", 1, 0, 1)
    assert has_element?(view, "#camera-catalog-form input[value='Borrador']")
  end

  defp assert_counts(view, state, cameras, areas, crossings) do
    assert has_element?(view, "#catalog-state-#{state} [data-count=cameras]", "#{cameras}")
    assert has_element?(view, "#catalog-state-#{state} [data-count=areas]", "Áreas #{areas}")

    assert has_element?(
             view,
             "#catalog-state-#{state} [data-count=crossings]",
             "Cruces #{crossings}"
           )
  end
end
