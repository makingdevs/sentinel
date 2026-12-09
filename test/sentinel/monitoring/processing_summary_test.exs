defmodule Sentinel.Monitoring.ProcessingSummaryTest do
  use ExUnit.Case, async: true
  alias Sentinel.Monitoring.ProcessingSummary

  test "empty, archived and disabled cameras yield six zero states" do
    empty = ProcessingSummary.from_entries([])
    assert empty.enabled == 0
    assert map_size(empty.states) == 6

    assert Enum.all?(empty.states, fn {_, counts} ->
             counts == %{cameras: 0, areas: 0, crossings: 0}
           end)

    archived =
      put_in(entry("archived", :active, :active), [:camera, :archived_at], DateTime.utc_now())

    disabled = %{
      entry("disabled", :active, :error)
      | area_enabled: false,
        counting_enabled: false
    }

    assert ProcessingSummary.from_entries([archived, disabled]) == empty
  end

  test "maps runtime states including unknown and nil enabled states" do
    for status <- [
          :active,
          :saturated,
          :error,
          :capacity,
          :loading,
          :no_areas,
          :disabled,
          nil,
          :unknown
        ] do
      expected =
        if status in [:active, :saturated, :error, :capacity, :loading],
          do: status,
          else: :pending

      summary = ProcessingSummary.from_entries([entry("one", status, status)])
      assert summary.enabled == 1
      assert summary.states[expected] == %{cameras: 1, areas: 1, crossings: 1}
      assert Enum.sum(Enum.map(summary.states, fn {_, counts} -> counts.cameras end)) == 1
    end
  end

  test "unique camera IDs are independent of shared feeds and capture history" do
    one = entry("one", :active, :active)
    two = entry("two", :active, :active)
    summary = ProcessingSummary.from_entries([one, one, two])
    assert summary.enabled == 2
    assert summary.states.active == %{cameras: 2, areas: 2, crossings: 2}
  end

  test "mixed processors overlap, shared problems count once and stale disabled states are ignored" do
    mixed = entry("mixed", :active, :saturated)
    problem = entry("problem", :saturated, :saturated)
    stale = %{entry("stale", :error, :active) | area_enabled: false}
    summary = ProcessingSummary.from_entries([mixed, problem, stale])
    assert summary.enabled == 3
    assert summary.states.active == %{cameras: 2, areas: 1, crossings: 1}
    assert summary.states.saturated == %{cameras: 2, areas: 1, crossings: 2}
    assert summary.states.error == %{cameras: 0, areas: 0, crossings: 0}
  end

  defp entry(id, area, crossing) do
    %{
      camera: %{id: id, archived_at: nil},
      area_enabled: true,
      area_status: area,
      counting_enabled: true,
      counting_status: crossing,
      area_last_capture: nil,
      last_capture: nil,
      sources: ["same-physical-feed"]
    }
  end
end
