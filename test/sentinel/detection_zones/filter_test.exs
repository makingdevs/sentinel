defmodule Sentinel.DetectionZones.FilterTest do
  use ExUnit.Case, async: true
  alias Sentinel.Detection.Filter
  alias Sentinel.DetectionZones.{Zone, ZoneSet}

  defp set(revision \\ 1) do
    %ZoneSet{
      revision: revision,
      zones: [
        %Zone{
          id: "a",
          name: "Acceso",
          classes: [0, 2],
          vertices: [
            %{"x" => 0, "y" => 0},
            %{"x" => 1, "y" => 0},
            %{"x" => 1, "y" => 1},
            %{"x" => 0, "y" => 1}
          ]
        }
      ]
    }
  end

  defp state do
    {_, state} = Filter.handle_init(%{}, %Filter{engine: "python", generation: "g", zones: set()})
    {_, state} = Filter.handle_stream_format(:input, format(), %{}, state)
    state
  end

  defp format,
    do: %Membrane.RawVideo{
      width: 100,
      height: 100,
      framerate: {25, 1},
      pixel_format: :RGB,
      aligned: true
    }

  defp output(state, pts \\ 0) do
    {actions, state} =
      Filter.handle_buffer(:input, %Membrane.Buffer{payload: <<>>, pts: pts}, %{}, state)

    {_, buffer} = Keyword.fetch!(actions, :buffer)
    {buffer.metadata.detection_zones, state}
  end

  defp infer(state, objects) do
    state = %{
      state
      | worker: self(),
        busy: 1,
        inflight_format: {100, 100},
        inflight_epoch: state.observation_epoch,
        timer: Process.send_after(self(), :unused, 60_000)
    }

    {_, state} =
      Filter.handle_info(
        {:detector_result, self(), 1, 0, System.monotonic_time(:millisecond), {:ok, objects}, 1},
        %{},
        state
      )

    state
  end

  test "absent sample is unavailable; valid empty is empty; age/PTS expiration is unavailable" do
    state = state()
    assert {%{areas: [%{state: :unavailable}], generation: "g"}, _} = output(state)
    empty = infer(state, [])
    assert {%{areas: [%{state: :empty, counts: %{0 => 0, 2 => 0}}]}, _} = output(empty)

    assert {%{areas: [%{state: :unavailable}]}, _} =
             output(%{empty | result_at: System.monotonic_time(:millisecond) - 501})

    assert {%{areas: [%{state: :unavailable}]}, _} = output(empty, Membrane.Time.seconds(1))
  end

  test "counts the shared sample and invalidates in-flight work on revision and repeated format" do
    objects = [%{"class_id" => 2, "confidence" => 0.9, "xyxy" => [20, 20, 80, 80]}]
    state = infer(state(), objects)
    assert {%{areas: [%{state: :occupied, counts: %{2 => 1}}]}, _} = output(state)

    busy = %{
      state
      | worker: self(),
        busy: 2,
        inflight_epoch: state.observation_epoch,
        timer: Process.send_after(self(), :unused, 60_000)
    }

    {_, changed} = Filter.handle_parent_notification({:zones_changed, set(2)}, %{}, busy)
    assert {%{revision: 2, areas: [%{state: :unavailable}]}, _} = output(changed)

    {_, late} =
      Filter.handle_info(
        {:detector_result, self(), 2, 0, System.monotonic_time(:millisecond), {:ok, objects}, 1},
        %{},
        changed
      )

    assert {%{areas: [%{state: :unavailable}]}, _} = output(late)
    assert {[], ^late} = Filter.handle_parent_notification({:zones_changed, set(1)}, %{}, late)

    {_, removed} =
      Filter.handle_parent_notification({:zones_changed, %{set(3) | zones: []}}, %{}, late)

    assert {%{revision: 3, areas: []}, _} = output(removed)

    busy = %{
      state
      | busy: 3,
        inflight_epoch: state.observation_epoch,
        timer: Process.send_after(self(), :unused, 60_000)
    }

    {_, changed} = Filter.handle_stream_format(:input, format(), %{}, busy)

    {_, changed} =
      Filter.handle_info(
        {:detector_result, self(), 3, 0, System.monotonic_time(:millisecond), {:ok, objects}, 1},
        %{},
        changed
      )

    assert {%{areas: [%{state: :unavailable}]}, _} = output(changed)
  end

  test "backend errors clear a previously fresh empty result immediately" do
    state = infer(state(), [])
    state = %{state | busy: 2, timer: Process.send_after(self(), :unused, 60_000)}

    {_, state} =
      Filter.handle_info(
        {:detector_result, self(), 2, 0, 0, {:error, :backend_failed}, 1},
        %{},
        state
      )

    assert {%{areas: [%{state: :unavailable}]}, _} = output(state)
  end
end
