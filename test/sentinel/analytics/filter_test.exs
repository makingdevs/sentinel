defmodule Sentinel.Analytics.FilterTest do
  use ExUnit.Case, async: true
  alias Sentinel.Detection.Filter
  alias Sentinel.DetectionZones.{Zone, ZoneSet}
  alias Sentinel.VisitorCounting.Rule

  defp state(rule? \\ false) do
    camera = Ecto.UUID.generate()

    zones = %ZoneSet{
      camera_id: camera,
      revision: 1,
      zones: [
        %Zone{
          id: Ecto.UUID.generate(),
          name: "Area",
          classes: [0],
          vertices: [
            %{"x" => 0.0, "y" => 0.0},
            %{"x" => 1.0, "y" => 0.0},
            %{"x" => 1.0, "y" => 1.0},
            %{"x" => 0.0, "y" => 1.0}
          ]
        }
      ]
    }

    rule = %Rule{camera_id: camera, engine: "elixir"}

    {_, state} =
      Filter.handle_init(%{}, %Filter{
        camera_id: camera,
        zones: zones,
        counting_rule: if(rule?, do: rule),
        engine: "elixir",
        generation: "shared"
      })

    format = %Membrane.RawVideo{
      width: 64,
      height: 64,
      framerate: {25, 1},
      pixel_format: :RGB,
      aligned: true
    }

    {_, state} = Filter.handle_stream_format(:input, format, %{}, state)
    {%{state | worker: self(), ready?: true}, rule, zones}
  end

  test "one inference result evaluates both consumers exactly once" do
    {state, _, _} = state(true)
    input = %Membrane.Buffer{payload: :binary.copy(<<11, 22, 33>>, 64 * 64), pts: 0}
    {_, state} = Filter.handle_buffer(:input, input, %{}, state)
    assert_receive {:infer, frame}
    assert frame.payload == input.payload
    assert state.inflight_frame == frame
    objects = [%{"class_id" => 0, "confidence" => 0.9, "xyxy" => [10, 10, 30, 40]}]

    message =
      {:detector_result, self(), frame.frame_id, frame.pts, frame.captured_at, {:ok, objects}, 1}

    {actions, state} = Filter.handle_info(message, %{}, state)
    assert {:notify_parent, {:analytics_progress, 0}} in actions
    assert {:notify_parent, :area_progress} in actions
    assert hd(state.zone_results).counts == %{0 => 1}
    assert map_size(state.tracker.tracks) == 1
    assert {[], ^state} = Filter.handle_info(message, %{}, state)
    refute_received {:infer, _}
  end

  test "attaching crossings rejects an older area-only inference with no crossing frame" do
    {state, rule, zones} = state()
    input = %Membrane.Buffer{payload: :binary.copy(<<0>>, 64 * 64 * 3), pts: 0}
    {_, state} = Filter.handle_buffer(:input, input, %{}, state)
    assert_receive {:infer, frame}
    assert state.inflight_frame == nil

    {[], state} =
      Filter.handle_parent_notification(
        {:analytics_config, rule.camera_id, rule, zones},
        %{},
        state
      )

    assert state.worker == self()

    {actions, state} =
      Filter.handle_info(
        {:detector_result, self(), frame.frame_id, frame.pts, frame.captured_at, {:ok, []}, 1},
        %{},
        state
      )

    assert actions == []
    assert state.result_at == nil
    assert state.busy == nil
    assert state.objects == []
  end

  test "area edits preserve crossing tracking, area detach releases ownership, crossing detach resets tracking" do
    {state, rule, zones} = state(true)
    assert Sentinel.AreaCaptures.Source.claim(rule.camera_id)
    tracker = %{state.tracker | next_id: 77}
    state = %{state | tracker: tracker, objects: [%{class_idx: 0}], result_at: 123}
    next_zones = %{zones | revision: zones.revision + 1}

    {[], changed} =
      Filter.handle_parent_notification(
        {:analytics_config, rule.camera_id, rule, next_zones},
        %{},
        state
      )

    assert changed.tracker == tracker
    assert changed.tracking_session == state.tracking_session
    assert changed.observation_epoch == state.observation_epoch + 1
    assert changed.result_at == nil

    {[], detached} =
      Filter.handle_parent_notification(
        {:analytics_config, rule.camera_id, rule, nil},
        %{},
        changed
      )

    assert detached.camera_id == nil
    assert detached.counting_rule == rule
    assert Registry.lookup(Sentinel.AreaCaptures.Registry, rule.camera_id) == []
    assert detached.tracker == tracker

    {[], only_areas} =
      Filter.handle_parent_notification(
        {:analytics_config, rule.camera_id, nil, zones},
        %{},
        detached
      )

    assert only_areas.counting_rule == nil
    assert only_areas.tracker != tracker
    assert only_areas.tracking_session != detached.tracking_session
    assert only_areas.camera_id == rule.camera_id
    assert only_areas.worker == self()
  end

  test "shared pipeline delivers dynamic config before and after track setup" do
    state = %{camera_id: "camera", rule: nil, zones: nil}
    config = %{rule: %Rule{camera_id: "camera"}, zones: %ZoneSet{camera_id: "camera"}}

    {[], next} =
      Sentinel.Analytics.Pipeline.handle_info(
        {:analytics_config, config},
        %{children: %{}},
        state
      )

    assert next.rule == config.rule
    assert next.zones == config.zones

    assert {[notify_child: {:detector, {:analytics_config, "camera", nil, nil}}], _} =
             Sentinel.Analytics.Pipeline.handle_info(
               {:analytics_config, %{rule: nil, zones: nil}},
               %{children: %{detector: %{}}},
               next
             )
  end
end
