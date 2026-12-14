defmodule Sentinel.OperationalHistoryTest do
  use Sentinel.DataCase, async: false
  import Sentinel.OperationalReportFixtures
  alias Sentinel.OperationalReports.{Archive, Coverage}
  alias Sentinel.{OperationalReports, VisitorCounting}
  @start ~U[2026-12-10 14:00:00.000000Z]
  @now ~U[2026-12-12 18:00:00.000000Z]
  defp report(attrs \\ %{}),
    do:
      OperationalReports.report(
        Map.merge(%{"from" => "2026-12-10", "until" => "2026-12-10"}, attrs),
        now: @now
      )

  test "retention archives atomically, retries and late duplicate keys do not double counts, partial bins are exact" do
    source = operational_source()
    first = operational_event(source.camera_id, @start)
    operational_event(source.camera_id, DateTime.add(@start, 2400))
    assert {:ok, before} = report()

    assert %{deleted: 2} =
             Sentinel.VisitorCounting.Retention.prune(days: 1, now: @now, dry_run: false)

    assert {:ok, after_prune} = report()
    assert after_prune.summary == before.summary

    assert Repo.query!("SELECT sum(count) FROM operational_hourly_crossings").rows == [
             [Decimal.new(2)]
           ]

    assert %{deleted: 0} =
             Sentinel.VisitorCounting.Retention.prune(days: 1, now: @now, dry_run: false)

    # A duplicate arriving after raw retention is suppressed by the durable key.
    attrs = first |> Map.from_struct() |> Map.drop([:id, :__meta__, :inserted_at])
    assert {:ok, _, :inserted} = VisitorCounting.create_event(attrs)
    assert {:ok, duplicated} = report()
    assert duplicated.summary.crossings == 2

    assert %{deleted: 1} =
             Sentinel.VisitorCounting.Retention.prune(days: 1, now: @now, dry_run: false)

    assert Repo.query!("SELECT sum(count) FROM operational_hourly_crossings").rows == [
             [Decimal.new(2)]
           ]

    assert {:ok, partial} = report(%{"as_of" => "2026-12-10T14:30:00Z"})
    assert partial.summary.crossings == 1
    operational_event(source.camera_id, DateTime.add(@start, 10))

    assert %{deleted: 1} =
             Sentinel.VisitorCounting.Retention.prune(days: 1, now: @now, dry_run: false)

    assert {:ok, late} = report()
    assert late.summary.crossings == 3
  end

  test "an archive rollback does not leave a durable increment" do
    source = operational_source()
    event = operational_event(source.camera_id, @start)

    assert {:error, :abort} =
             Repo.transact(fn ->
               Archive.preserve!([event.id])
               {:error, :abort}
             end)

    assert Repo.query!("SELECT count(*) FROM operational_crossing_facts").rows == [[0]]
    assert Repo.get(Sentinel.VisitorCounting.PassageEvent, event.id)
  end

  test "coverage and loss spanning an hour boundary are counted exactly once" do
    source = operational_source()

    assert {:ok, 1} =
             Coverage.record_interval(
               source.camera_id,
               "crossings",
               1,
               @start,
               DateTime.add(@start, 7200)
             )

    assert {:ok, _} =
             Coverage.record_gap(
               source.camera_id,
               "crossings",
               DateTime.add(@start, 3570),
               DateTime.add(@start, 3630)
             )

    assert {:ok, data} = report(%{"granularity" => "hour", "as_of" => "2026-12-10T16:00:00Z"})
    assert data.summary.expected_seconds == 7200
    assert data.summary.covered_seconds == 7140
    assert Enum.map(data.series, & &1.covered_seconds) == [3570, 3570]
  end

  test "coverage unions overlapping intervals, leaves gaps unknown and enables only equivalent rankings" do
    source = operational_source()
    base = DateTime.add(@start, -7 * 86_400)

    for day <- [@start, base] do
      operational_event(source.camera_id, day)

      assert {:ok, 1} =
               Coverage.record_interval(
                 source.camera_id,
                 "crossings",
                 1,
                 day,
                 DateTime.add(day, 3600)
               )

      assert {:ok, 1} =
               Coverage.record_interval(
                 source.camera_id,
                 "crossings",
                 1,
                 day,
                 DateTime.add(day, 3600)
               )
    end

    assert {:ok, partial} = report()
    assert partial.summary.covered_seconds == 3600
    assert partial.summary.quality == "parcial"
    refute partial.summary.eligible

    for day <- [@start, base],
        do:
          Coverage.record_interval(
            source.camera_id,
            "crossings",
            1,
            DateTime.add(day, 3600),
            DateTime.add(day, 13 * 3600)
          )

    assert {:ok, complete} = report()
    assert complete.summary.quality == "completa"
    assert complete.summary.eligible
    assert [%{rank: 1}] = complete.ranking
    # Persisted writer-loss gaps subtract time once even when reported twice.
    for _ <- 1..2,
        do: Coverage.record_gap(source.camera_id, "crossings", @start, DateTime.add(@start, 60))

    assert {:ok, with_gap} = report()
    assert with_gap.summary.covered_seconds == 13 * 3600 - 60
    assert with_gap.summary.quality == "parcial"

    assert {:ok, 0} =
             Coverage.record_interval(
               source.camera_id,
               "crossings",
               99,
               @start,
               DateTime.add(@start, 100)
             )

    assert {:error, :invalid_interval} =
             Coverage.record_interval(source.camera_id, "crossings", 1, @start, @start)
  end

  test "coverage collector accepts only consecutive observations with matching generation and bounded gap" do
    owner = self()

    pid =
      start_supervised!(
        {Coverage,
         name: nil,
         persist: fn camera, kind, rev, first, last ->
           send(owner, {:interval, camera, kind, rev, first, last})
           {:ok, 1}
         end}
      )

    for {ms, generation} <- [
          {0, "a"},
          {200, "a"},
          {200, "a"},
          {400, "b"},
          {600, "b"},
          {2000, "b"}
        ] do
      GenServer.cast(
        pid,
        {:observe, "camera", "crossings", 1, generation, DateTime.add(@start, ms, :millisecond),
         ms}
      )
    end

    _ = :sys.get_state(pid)
    send(pid, :flush)

    assert_receive {:interval, "camera", "crossings", 1, ~U[2026-12-10 14:00:00.400000Z],
                    ~U[2026-12-10 14:00:00.600000Z]}

    assert_receive {:interval, "camera", "crossings", 1, @start, ~U[2026-12-10 14:00:00.200000Z]}
    refute_receive {:interval, _, _, _, _, _}, 0
  end

  test "a burst of more than 256 failed writes retains the first and last loss" do
    source = operational_source()
    pid = start_supervised!({Coverage, name: nil})
    Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)

    for n <- 0..329 do
      GenServer.cast(
        pid,
        {:gap, source.camera_id, "crossings", DateTime.add(@start, n * 10, :millisecond)}
      )
    end

    _ = :sys.get_state(pid)
    send(pid, :flush)
    _ = :sys.get_state(pid)

    assert [gap] =
             Repo.all(
               from g in Sentinel.OperationalReports.ObservationGap,
                 where: g.camera_id == ^source.camera_id
             )

    radius = Sentinel.Detection.get(:max_box_age_ms, 500)
    assert gap.from == DateTime.add(@start, -radius, :millisecond)
    assert gap.until == DateTime.add(@start, 3290 + radius, :millisecond)
  end
end
