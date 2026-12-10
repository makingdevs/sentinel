defmodule Sentinel.AreaCaptures.ArrivalsTest do
  use ExUnit.Case, async: true
  alias Sentinel.AreaCaptures.Arrivals

  defp packet(at, observation, now) do
    %{
      source: self(),
      width: 64,
      height: 64,
      generation: "test",
      epoch: 0,
      revision: 1,
      observed_at: at,
      observation: observation,
      at: DateTime.add(now, at, :millisecond)
    }
  end

  test "additional captures wait ten seconds and group consecutive arrivals" do
    now = DateTime.utc_now()
    state = Arrivals.new(1, now)

    {state, captures} = observe_range(state, 2, 0..3, now)
    assert captures == []
    {state, captures} = observe_range(state, 3, 4..19, now)
    assert captures == []
    {state, true} = Arrivals.observe(state, 3, packet(10_000, 21, now))
    {_state, captures} = observe_range(state, 3, 21..45, now)
    assert captures == []
  end

  test "an increase needs two continuous seconds even after the capture interval" do
    now = DateTime.utc_now()
    state = Arrivals.new(1, DateTime.add(now, -20))
    {state, captures} = observe_range(state, 2, 0..3, now)
    assert captures == []
    {_state, true} = Arrivals.observe(state, 2, packet(2_000, 5, now))
  end

  test "a brief three to two to three fluctuation never captures again" do
    now = DateTime.utc_now()
    state = Arrivals.new(3, DateTime.add(now, -20))
    {state, captures} = observe_range(state, 2, 0..8, now)
    assert captures == []
    {state, captures} = observe_range(state, 3, 9..30, now)
    assert captures == []
    assert state.baseline == 3
  end

  test "five continuous seconds of lower occupancy rearm genuine arrivals" do
    now = DateTime.utc_now()
    state = Arrivals.new(3, DateTime.add(now, -20))
    {state, captures} = observe_range(state, 2, 0..10, now)
    assert captures == []
    assert state.baseline == 2
    {_state, captures} = observe_range(state, 3, 11..15, now)
    assert captures == [7_500]
  end

  test "an interrupted decrease cannot rearm the previous count" do
    now = DateTime.utc_now()
    state = Arrivals.new(3, DateTime.add(now, -20))
    {state, []} = observe_range(state, 2, 0..6, now)
    {state, false} = Arrivals.observe(state, 2, packet(5_000, 20, now))
    {state, []} = observe_range(state, 2, 11..16, now)
    {_state, captures} = observe_range(state, 3, 17..25, now)
    assert captures == []
  end

  defp observe_range(state, count, range, now) do
    Enum.reduce(range, {state, []}, fn n, {state, captures} ->
      {state, capture?} = Arrivals.observe(state, count, packet(n * 500, n + 1, now))
      {state, if(capture?, do: captures ++ [n * 500], else: captures)}
    end)
  end

  test "fluctuations, duplicate frames, interruptions and source changes cannot confirm an increase" do
    now = DateTime.utc_now()
    state = Arrivals.new(1, DateTime.add(now, -10))
    {state, false} = Arrivals.observe(state, 2, packet(0, 1, now))
    {same, false} = Arrivals.observe(state, 2, packet(100, 1, now))
    assert same.samples == 1
    {state, false} = Arrivals.observe(state, 1, packet(500, 2, now))
    {state, false} = Arrivals.observe(state, 2, packet(1000, 3, now))
    {state, false} = Arrivals.observe(state, 2, packet(5000, 4, now))
    assert state.samples == 1
    {state, false} = Arrivals.observe(state, 2, %{packet(5500, 5, now) | generation: "new"})
    assert state.samples == 1
    {state, false} = Arrivals.observe(state, 0, packet(6000, 6, now))
    assert state.candidate == nil
    assert state.baseline == 1
  end
end
