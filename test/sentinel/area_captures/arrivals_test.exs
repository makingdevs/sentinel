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

  test "stable increases capture once, decreases rearm, cooldown delays without losing arrival" do
    now = DateTime.utc_now()
    state = Arrivals.new(1, now)
    {state, false} = Arrivals.observe(state, 2, packet(0, 1, now))
    {state, false} = Arrivals.observe(state, 2, packet(500, 2, now))
    {state, false} = Arrivals.observe(state, 2, packet(1000, 3, now))

    {state, captured?} =
      Enum.reduce(3..6, {state, false}, fn n, {state, _} ->
        Arrivals.observe(state, 2, packet(n * 500, n + 1, now))
      end)

    assert captured?
    assert state.baseline == 2
    {state, false} = Arrivals.observe(state, 2, packet(3500, 8, now))
    {state, false} = Arrivals.observe(state, 1, packet(4000, 9, now))
    {state, false} = Arrivals.observe(state, 1, packet(4500, 10, now))
    {state, false} = Arrivals.observe(state, 1, packet(5000, 11, now))
    assert state.baseline == 1
    {state, false} = Arrivals.observe(state, 2, packet(5500, 12, now))
    {state, false} = Arrivals.observe(state, 2, packet(6000, 13, now))
    {_state, true} = Arrivals.observe(state, 2, packet(6500, 14, now))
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
