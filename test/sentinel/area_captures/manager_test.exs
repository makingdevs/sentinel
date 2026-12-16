defmodule Sentinel.AreaCaptures.ManagerTest do
  use Sentinel.DataCase, async: false
  import Sentinel.MonitoringFixtures
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.{AreaCaptures, DetectionZones, Monitoring}
  alias Sentinel.AreaCaptures.Manager

  setup do
    camera_catalog_fixture()
    previous = Application.get_env(:sentinel, :area_captures, [])

    Application.put_env(
      :sentinel,
      :area_captures,
      Keyword.merge(previous, pipeline_module: Sentinel.TestMediaPipeline, reconnect_ms: 1)
    )

    Application.put_env(:sentinel, :media_test_owner, self())

    start_supervised!(
      {DynamicSupervisor, name: Sentinel.TestMediaSupervisor, strategy: :one_for_one}
    )

    for id <- ~w(division-1 division-2),
        do: camera_source_fixture(id, "secundaria", "rtsp://example.test/#{id}")

    on_exit(fn ->
      Application.put_env(:sentinel, :area_captures, previous)
      Application.delete_env(:sentinel, :media_test_owner)
    end)

    :ok
  end

  test "starts configured areas without viewers, bounds capacity and stops disabled workers" do
    enabled_area_fixture("division-1")
    enabled_area_fixture("division-2")
    start_supervised!({Manager, max_cameras: 1})

    assert_receive {:media_started, first,
                    %{camera_id: "division-1", engine: "elixir", zones: zones}}

    assert length(zones.zones) == 1
    assert Manager.status("division-2") == :capacity

    assert Registry.lookup(Sentinel.Monitoring.Registry, {"division-1", "secundaria", "elixir"}) ==
             []

    Manager.sync()
    refute_received {:media_started, _, _}
    ref = Process.monitor(first)
    {:ok, _} = DetectionZones.configure_capture("division-1", %{capture_enabled: false})
    Manager.sync()
    assert_receive {:DOWN, ^ref, :process, ^first, :normal}
    assert_receive {:media_started, _, %{camera_id: "division-2"}}, 5_000
    assert Manager.status("division-1") == :disabled
  end

  @tag :tmp_dir
  test "operator pause stops producers and resume preserves enabled settings", %{tmp_dir: dir} do
    previous = Application.get_env(:sentinel, :media_pause_root)
    Application.put_env(:sentinel, :media_pause_root, Path.join(dir, "pause"))
    on_exit(fn -> Application.put_env(:sentinel, :media_pause_root, previous) end)
    enabled_area_fixture("division-1")
    start_supervised!({Manager, []})
    assert_receive {:media_started, pipeline, _}, 5_000
    ref = Process.monitor(pipeline)
    {:ok, nonce} = Sentinel.MediaStorage.Pause.request()
    assert :ok = Manager.sync()
    assert_receive {:DOWN, ^ref, :process, ^pipeline, :normal}, 5_000

    assert Sentinel.MediaStorage.Pause.status().acknowledgements.area_captures["phase"] ==
             "paused"

    assert Enum.any?(DetectionZones.capture_sets(), &(&1.camera_id == "division-1"))
    assert :ok = Sentinel.MediaStorage.Pause.release(nonce)
    assert :ok = Manager.sync()
    assert_receive {:media_started, _replacement, _}, 5_000
  end

  test "connection loss starts a new generation, status reflects the area worker and shutdown cleans up" do
    enabled_area_fixture("division-1")
    start_supervised!({Manager, []})
    assert_receive {:media_started, first, previous}
    GenServer.stop(first, :normal)
    assert_receive {:media_started, second, next}
    assert next.generation != previous.generation
    send(next.owner, {:area_status, second, :active})
    _ = :sys.get_state(next.owner)
    assert Manager.status("division-1") == :active
    assert Sentinel.VisitorCounting.Manager.status("division-1") == :disabled
    ref = Process.monitor(second)
    stop_supervised!(Manager)
    assert_receive {:DOWN, ^ref, :process, ^second, :normal}
  end

  test "engine/zone revision and source changes restart only the affected area worker" do
    enabled_area_fixture("division-1")
    enabled_area_fixture("division-2")
    start_supervised!({Manager, max_cameras: 2})
    assert_receive {:media_started, first, %{camera_id: "division-1"}}
    assert_receive {:media_started, other, %{camera_id: "division-2"}}
    other_ref = Process.monitor(other)
    ref = Process.monitor(first)
    {:ok, _} = DetectionZones.configure_capture("division-1", %{capture_engine: "python"})
    Manager.sync()
    assert_receive {:DOWN, ^ref, :process, ^first, :normal}
    assert_receive {:media_started, replacement, %{camera_id: "division-1", engine: "python"}}
    ref = Process.monitor(replacement)
    camera = Monitoring.get_camera("division-1")

    {:ok, _} =
      Monitoring.save_camera(
        Map.take(camera, [:id, :label, :branch, :color]),
        %{"secundaria" => "rtsp://example.test/replaced"}
      )

    assert_receive {:DOWN, ^ref, :process, ^replacement, :normal}

    assert_receive {:media_started, _,
                    %{camera_id: "division-1", source_url: "rtsp://example.test/replaced"}}

    refute_received {:DOWN, ^other_ref, :process, ^other, _}
  end

  test "archive disables area processing, preserves history, and restore does not reactivate it" do
    zones = enabled_area_fixture("division-1")
    historical = episode_fixture(%{camera_id: "division-1", zone_id: hd(zones.zones).id})
    start_supervised!({Manager, []})
    assert_receive {:media_started, pipeline, %{camera_id: "division-1"}}
    ref = Process.monitor(pipeline)
    {:ok, _} = Monitoring.archive_camera("division-1")
    Manager.sync()
    assert_receive {:DOWN, ^ref, :process, ^pipeline, :normal}
    refute DetectionZones.get_zone_set("division-1").capture_enabled
    assert AreaCaptures.get_episode(historical.id)
    {:ok, _} = Monitoring.restore_camera("division-1")
    Manager.sync()
    assert Manager.status("division-1") == :disabled
    refute_received {:media_started, _, _}
  end

  test "removing every enabled zone stops processing without closing the historical episode" do
    set = enabled_area_fixture("division-1")
    historical = episode_fixture(%{camera_id: "division-1", zone_id: hd(set.zones).id})
    start_supervised!({Manager, []})
    assert_receive {:media_started, pipeline, _}
    ref = Process.monitor(pipeline)

    {:ok, _} =
      DetectionZones.save_zone_set("division-1", set, %{
        "revision" => to_string(set.revision),
        "zones" => []
      })

    Manager.sync()
    assert_receive {:DOWN, ^ref, :process, ^pipeline, :normal}
    assert Manager.status("division-1") == :disabled
    assert is_nil(AreaCaptures.get_episode(historical.id).ended_at)
    assert AreaCaptures.catalog_details(["division-1"])["division-1"].area_status == :no_areas
  end
end
