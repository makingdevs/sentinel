defmodule Sentinel.DetectionZones.DrawerTest do
  use ExUnit.Case, async: true
  alias Sentinel.Detection.Drawer
  alias Sentinel.DetectionZones.{Zone, Evaluator}

  test "areas draw without boxes, names are escaped and revision/removal invalidate cache" do
    format = %Membrane.RawVideo{
      width: 320,
      height: 240,
      framerate: {25, 1},
      pixel_format: :RGB,
      aligned: true
    }

    {_, state} = Drawer.handle_stream_format(:input, format, %{}, %{})

    zone = %Zone{
      id: "a",
      name: "<Acceso & 'autos'>",
      vertices: [%{"x" => 0.1, "y" => 0.1}, %{"x" => 0.9, "y" => 0.1}, %{"x" => 0.5, "y" => 0.9}]
    }

    payload = :binary.copy(<<0, 0, 0>>, 320 * 240)
    zones = %{revision: 1, generation: "a", areas: Evaluator.unavailable([zone])}
    {rendered, state} = Drawer.render(payload, [], zones, state)
    assert rendered != payload
    overlay = state.overlay
    {^rendered, state} = Drawer.render(payload, [], zones, state)
    assert state.overlay == overlay

    {_, state} =
      Drawer.render(
        payload,
        [],
        %{zones | revision: 2, areas: Evaluator.evaluate([zone], [], 320, 240)},
        state
      )

    assert state.zones.revision == 2
    {^payload, state} = Drawer.render(payload, [], %{zones | revision: 3, areas: []}, state)
    assert state.overlay == nil
  end
end
