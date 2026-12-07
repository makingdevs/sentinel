defmodule Sentinel.DetectionZones.Evaluator do
  @moduledoc "Instantaneous center-in-polygon counts, independent for each enabled area."
  alias Sentinel.DetectionZones.Geometry

  def evaluate(zones, objects, width, height) when width > 0 and height > 0 do
    for zone <- Enum.take(zones, 8), zone.enabled do
      counts = Map.new(zone.classes, &{&1, 0})

      counts =
        Enum.reduce(Enum.take(objects, 100), counts, fn object, counts ->
          if object.class_idx in zone.classes and object.prob >= zone.confidence and
               Geometry.contains?(zone.vertices, object.bbox.cx / width, object.bbox.cy / height) do
            Map.update!(counts, object.class_idx, &(&1 + 1))
          else
            counts
          end
        end)

      %{
        zone: zone,
        counts: counts,
        state: if(Enum.any?(counts, fn {_, n} -> n > 0 end), do: :occupied, else: :empty)
      }
    end
  end

  def unavailable(zones),
    do:
      for(
        zone <- Enum.take(zones, 8),
        zone.enabled,
        do: %{zone: zone, counts: %{}, state: :unavailable}
      )
end
