defmodule Sentinel.AreaCaptures.MachineTest do
  use ExUnit.Case, async: true
  alias Sentinel.AreaCaptures.Machine

  defp step(machine, status, at, context \\ :source),
    do: Machine.observe(machine, status, at, context, at)

  test "one opening through long occupancy; short absence cancels; ten valid seconds close" do
    {m, :open} = step(Machine.new(), :occupied, 0)
    {m, :seen} = step(m, :occupied, 100)
    {m, :none} = step(m, :empty, 200)
    {m, :seen} = step(m, :occupied, 300)
    {m, :none} = step(m, :empty, 400)

    m =
      Enum.reduce(1..19, m, fn n, m ->
        {m, :none} = step(m, :empty, 400 + n * 500)
        m
      end)

    {m, :close} = step(m, :empty, 10_400)
    {_m, :open} = step(m, :occupied, 10_500)
  end

  test "unknown, gap, source, format or revision changes never close an open episode" do
    for context <- [:same, :other] do
      {m, :none} = step(Machine.new(true), :empty, 0, :same)
      {m, :none} = step(m, :unavailable, 200, context)
      {m, :none} = step(m, :empty, 30_000, context)
      assert m.open?
      assert m.absent_since == 30_000
    end

    {m, :none} = step(Machine.new(true), :empty, 0)
    {m, :none} = step(m, :empty, 20_000)
    assert m.absent_since == 20_000
    {m, :none} = step(m, :empty, 20_200, :new_revision)
    assert m.absent_since == 20_200
  end

  test "restart hydrates open state and repeated observation cannot advance absence" do
    {m, :none} = Machine.observe(Machine.new(true), :empty, 0, :source, :same)
    {m, :none} = Machine.observe(m, :empty, 10_000, :source, :same, max_gap_ms: 20_000)
    assert m.open?
    assert m.absent_since == 0
    {m, :none} = step(Machine.new(true), :empty, 40_000)
    assert m.open?
  end
end
