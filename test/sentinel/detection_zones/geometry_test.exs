defmodule Sentinel.DetectionZones.GeometryTest do
  use ExUnit.Case, async: true
  alias Sentinel.DetectionZones.{Geometry, Evaluator, Zone}
  defp points(list), do: Enum.map(list, fn {x, y} -> %{"x" => x, "y" => y} end)
  defp square, do: points([{0, 0}, {1, 0}, {1, 1}, {0, 1}])

  test "inside, outside, every edge and vertex in either orientation" do
    for polygon <- [square(), Enum.reverse(square())] do
      assert Geometry.contains?(polygon, 0.5, 0.5)
      refute Geometry.contains?(polygon, 1.1, 0.5)

      for {x, y} <- [{0, 0}, {1, 1}, {0, 0.5}, {1, 0.5}, {0.5, 0}, {0.5, 1}],
          do: assert(Geometry.contains?(polygon, x, y))
    end
  end

  test "concavity, implicit closure and malformed or nonsimple geometry" do
    concave = points([{0, 0}, {1, 0}, {0.5, 0.5}, {1, 1}, {0, 1}])
    assert {:ok, ^concave} = Geometry.normalize(concave)
    refute Geometry.contains?(concave, 0.9, 0.5)
    assert {:ok, polygon} = Geometry.normalize(square() ++ [hd(square())])
    assert polygon == square()

    for bad <- [
          nil,
          [],
          points([{0, 0}, {1, 1}, {0, 1}, {1, 0}]),
          points([{0, 0}, {0.5, 0.5}, {1, 1}]),
          points([{0, 0}, {1, 0}, {0.5, 0}, {1, 1}]),
          points([{0, 0}, {1, 0}, {0, 0}, {0, 1}]),
          [%{"x" => "0", "y" => 0} | tl(square())],
          [%{"x" => 2, "y" => 0} | tl(square())]
        ] do
      assert {:error, :invalid_polygon} = Geometry.normalize(bad)
    end
  end

  test "counts selected classes and thresholds independently, including overlaps and empty samples" do
    zones = [
      %Zone{id: "a", name: "Both", classes: [0, 2], vertices: square()},
      %Zone{id: "b", name: "People", classes: [0], confidence: 0.8, vertices: square()},
      %Zone{id: "c", enabled: false, vertices: square()}
    ]

    for {width, height} <- [{640, 480}, {1280, 720}] do
      objects =
        for {class, prob} <- [{0, 0.9}, {0, 0.6}, {2, 0.9}],
            do: %{class_idx: class, prob: prob, bbox: %{cx: width / 2, cy: height / 2}}

      assert [%{counts: %{0 => 2, 2 => 1}, state: :occupied}, %{counts: %{0 => 1}}] =
               Evaluator.evaluate(zones, objects, width, height)

      assert Enum.all?(Evaluator.evaluate(zones, [], width, height), &(&1.state == :empty))
      assert Enum.all?(Evaluator.unavailable(zones), &(&1.state == :unavailable))
    end
  end
end
