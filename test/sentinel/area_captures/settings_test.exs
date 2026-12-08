defmodule Sentinel.AreaCaptures.SettingsTest do
  use Sentinel.DataCase, async: true
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.{AreaCaptures, DetectionZones, Monitoring}

  setup do
    {:ok, camera} =
      Monitoring.save_camera(%{id: "area-settings", branch: "Sucursal", label: "Entrada"})

    %{camera: camera}
  end

  test "requires an active camera, enabled polygons and a supported engine", %{camera: camera} do
    assert {:error, cs} = DetectionZones.configure_capture(camera.id, %{capture_enabled: true})
    assert errors_on(cs).capture_enabled

    assert {:error, :unknown_camera} =
             DetectionZones.configure_capture("missing", %{capture_enabled: true})

    set = enabled_area_fixture(camera.id)
    assert set.capture_enabled
    assert set.capture_engine == "elixir"

    assert {:error, cs} =
             DetectionZones.configure_capture(camera.id, %{capture_engine: "invalid"})

    assert errors_on(cs).capture_engine
    assert Enum.map(DetectionZones.capture_sets(), & &1.camera_id) == [camera.id]
  end

  test "area and crossing capture timestamps and enablement remain separate", %{camera: camera} do
    set = enabled_area_fixture(camera.id)
    episode = episode_fixture(%{camera_id: camera.id, zone_id: hd(set.zones).id})
    [entry] = Monitoring.admin_cameras()
    assert entry.area_enabled
    refute entry.counting_enabled
    assert entry.area_last_capture == episode.started_at
    assert is_nil(entry.last_capture)
    assert AreaCaptures.count_episodes() == 1
  end
end
