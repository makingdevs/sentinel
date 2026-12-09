defmodule Sentinel.Detection.DrawerTest do
  use ExUnit.Case, async: true
  alias Sentinel.Detection.Drawer

  test "cached overlay preserves new frame pixels and is invalidated when empty" do
    format = %Membrane.RawVideo{
      width: 100,
      height: 100,
      framerate: {25, 1},
      pixel_format: :RGB,
      aligned: true
    }

    {_, state} = Drawer.handle_stream_format(:input, format, %{}, %{})
    object = %{class_idx: 0, class: "Persona", prob: 0.9, bbox: %{cx: 50, cy: 60, w: 30, h: 30}}
    red = :binary.copy(<<255, 0, 0>>, 10_000)
    blue = :binary.copy(<<0, 0, 255>>, 10_000)
    {first, state} = Drawer.render(red, [object], state)
    overlay = state.overlay
    {second, state} = Drawer.render(blue, [object], state)
    assert state.overlay == overlay
    assert byte_size(first) == byte_size(red)
    assert binary_part(first, 0, 3) == <<255, 0, 0>>
    assert binary_part(second, 0, 3) == <<0, 0, 255>>
    refute first == red
    {^blue, state} = Drawer.render(blue, [], state)
    assert state.overlay == nil
  end

  test "capture-only drawer bypasses duplicate and unclaimed frames; viewers still render" do
    format = %Membrane.RawVideo{
      width: 100,
      height: 100,
      framerate: {25, 1},
      pixel_format: :RGB,
      aligned: true
    }

    object = %{class_idx: 0, prob: 0.9, bbox: %{cx: 50, cy: 60, w: 30, h: 30}}
    payload = :binary.copy(<<20, 30, 40>>, 10_000)
    packet = %{source: self(), revision: 1, epoch: 0, observation: 1}

    buffer = %Membrane.Buffer{
      payload: payload,
      metadata: %{detected_objects: [object], area_capture: packet}
    }

    {_, state} = Drawer.handle_init(%{}, %{capture_only: true})
    {_, state} = Drawer.handle_stream_format(:input, format, %{}, state)
    state = %{state | capture_marker: {self(), 1, 0, 1}}
    {[buffer: {:output, duplicate}], state} = Drawer.handle_buffer(:input, buffer, %{}, state)
    assert duplicate.payload == payload
    assert state.overlay == nil
    unclaimed = %{buffer | metadata: Map.delete(buffer.metadata, :area_capture)}
    {[buffer: {:output, same}], _} = Drawer.handle_buffer(:input, unclaimed, %{}, state)
    assert same.payload == payload
    {_, viewer} = Drawer.handle_init(%{}, %{capture_only: false})
    {_, viewer} = Drawer.handle_stream_format(:input, format, %{}, viewer)
    {[buffer: {:output, rendered}], _} = Drawer.handle_buffer(:input, unclaimed, %{}, viewer)
    refute rendered.payload == payload
    # Format changes must retain capture-only mode and invalidate the marker/cache.
    {_, reset} = Drawer.handle_stream_format(:input, format, %{}, state)
    {[buffer: {:output, same}], _} = Drawer.handle_buffer(:input, unclaimed, %{}, reset)
    assert same.payload == payload
  end
end
