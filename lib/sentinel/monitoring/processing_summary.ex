defmodule Sentinel.Monitoring.ProcessingSummary do
  @moduledoc "Pure counts of unique catalog cameras per enabled processor and runtime state."

  @states [:active, :saturated, :error, :capacity, :loading, :pending]

  @doc "Counts non-archived cameras. State totals can overlap when processors differ."
  def from_entries(entries) do
    empty = %{cameras: MapSet.new(), areas: MapSet.new(), crossings: MapSet.new()}
    initial = %{enabled: MapSet.new(), states: Map.new(@states, &{&1, empty})}

    result = Enum.reduce(entries, initial, &count_entry/2)

    %{
      enabled: MapSet.size(result.enabled),
      states:
        Map.new(result.states, fn {state, counts} ->
          {state, Map.new(counts, fn {type, ids} -> {type, MapSet.size(ids)} end)}
        end)
    }
  end

  defp count_entry(%{camera: %{archived_at: archived_at}}, summary)
       when not is_nil(archived_at),
       do: summary

  defp count_entry(entry, summary) do
    summary
    |> count_processor(entry.camera.id, :areas, entry.area_enabled, entry.area_status)
    |> count_processor(entry.camera.id, :crossings, entry.counting_enabled, entry.counting_status)
  end

  defp count_processor(summary, _id, _type, false, _status), do: summary

  defp count_processor(summary, id, type, true, status) do
    state = if status in @states, do: status, else: :pending

    summary
    |> Map.update!(:enabled, &MapSet.put(&1, id))
    |> update_in([:states, state, :cameras], &MapSet.put(&1, id))
    |> update_in([:states, state, type], &MapSet.put(&1, id))
  end
end
