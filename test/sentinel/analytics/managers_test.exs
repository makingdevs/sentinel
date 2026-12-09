defmodule Sentinel.Analytics.ManagersTest do
  use Sentinel.DataCase, async: false
  import Sentinel.MonitoringFixtures
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.{AreaCaptures, DetectionZones, VisitorCounting}

  setup do
    camera_catalog_fixture()
    camera_source_fixture("division-1", "secundaria", "rtsp://example.test/shared")

    previous =
      Map.new(
        [:shared_analytics, :visitor_counting, :area_captures],
        &{&1, Application.get_env(:sentinel, &1, [])}
      )

    Application.put_env(:sentinel, :shared_analytics,
      pipeline_module: Sentinel.TestSharedMediaPipeline
    )

    Application.put_env(:sentinel, :shared_media_test_owner, self())

    for key <- [:visitor_counting, :area_captures] do
      Application.put_env(
        :sentinel,
        key,
        previous[key] |> Keyword.delete(:pipeline_module) |> Keyword.put(:reconnect_ms, 1)
      )
    end

    start_supervised!(
      {DynamicSupervisor, name: Sentinel.TestSharedMediaSupervisor, strategy: :one_for_one}
    )

    on_exit(fn ->
      for {key, value} <- previous, do: Application.put_env(:sentinel, key, value)
      Application.delete_env(:sentinel, :shared_media_test_owner)
    end)

    :ok
  end

  test "real camera controllers share, split on engine change, merge and disable independently" do
    enabled_area_fixture("division-1")
    {:ok, _} = VisitorCounting.configure_rule("division-1", %{enabled: true, engine: "elixir"})
    start_supervised!({AreaCaptures.Manager, []})
    assert_receive {:shared_media_started, first, first_options}
    assert first_options.engine == "elixir"
    assert first_options.rule == nil
    start_supervised!({VisitorCounting.Manager, []})
    assert_receive {:shared_media_config, ^first, %{rule: %{engine: "elixir"}, zones: zones}}
    assert zones.camera_id == "division-1"
    refute_received {:shared_media_started, _, _}

    Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_status")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "area_capture_status")
    send(first_options.owner, {:shared_status, first, :active})
    assert_receive {:visitor_status, "division-1", :active}
    assert_receive {:area_status, "division-1", :active}
    assert VisitorCounting.Manager.status("division-1") == :active
    assert AreaCaptures.Manager.status("division-1") == :active

    {:ok, _} = VisitorCounting.configure_rule("division-1", %{engine: "python"})
    VisitorCounting.Manager.sync()
    assert_receive {:shared_media_config, ^first, %{rule: nil, zones: ^zones}}
    assert_receive {:shared_media_started, second, second_options}
    assert second_options.engine == "python"
    assert second_options.zones == nil
    assert AreaCaptures.Manager.status("division-1") == :active

    first_ref = Process.monitor(first)
    {:ok, _} = DetectionZones.configure_capture("division-1", %{capture_engine: "python"})
    AreaCaptures.Manager.sync()
    assert_receive {:DOWN, ^first_ref, :process, ^first, :normal}

    assert_receive {:shared_media_config, ^second,
                    %{rule: %{engine: "python"}, zones: %{capture_engine: "python"}}}

    refute_received {:shared_media_started, _, _}
    send(second_options.owner, {:shared_status, second, :active})
    assert_receive {:visitor_status, "division-1", :active}
    assert_receive {:area_status, "division-1", :active}

    {:ok, _} = VisitorCounting.configure_rule("division-1", %{enabled: false})
    VisitorCounting.Manager.sync()
    assert_receive {:shared_media_config, ^second, %{rule: nil, zones: %{capture_enabled: true}}}
    assert VisitorCounting.Manager.status("division-1") == :disabled
    assert AreaCaptures.Manager.status("division-1") == :active
    second_ref = Process.monitor(second)
    {:ok, _} = DetectionZones.configure_capture("division-1", %{capture_enabled: false})
    AreaCaptures.Manager.sync()
    assert_receive {:DOWN, ^second_ref, :process, ^second, :normal}
    assert AreaCaptures.Manager.status("division-1") == :disabled
  end

  test "a shared media failure reconnects both controllers to one new generation" do
    enabled_area_fixture("division-1")
    {:ok, _} = VisitorCounting.configure_rule("division-1", %{enabled: true, engine: "elixir"})
    start_supervised!({AreaCaptures.Manager, []})
    assert_receive {:shared_media_started, first, old}
    start_supervised!({VisitorCounting.Manager, []})
    assert_receive {:shared_media_config, ^first, _}
    GenServer.stop(first, :normal)
    assert_receive {:shared_media_started, next, options}
    assert next != first
    assert options.generation != old.generation
    assert_receive {:shared_media_config, ^next, %{rule: rule, zones: zones}}
    assert rule.camera_id == "division-1"
    assert zones.camera_id == "division-1"
    refute_received {:shared_media_started, _, _}
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_status")
    send(options.owner, {:shared_status, next, :active})
    assert_receive {:visitor_status, "division-1", :active}
  end
end
