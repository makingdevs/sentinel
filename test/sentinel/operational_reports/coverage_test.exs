defmodule Sentinel.OperationalReports.CoverageTest do
  use ExUnit.Case, async: false
  alias Sentinel.OperationalReports.Coverage

  test "disabled observation returns nil and a full mailbox drops new evidence" do
    original = Application.get_env(:sentinel, :operational_coverage_enabled)
    on_exit(fn -> Application.put_env(:sentinel, :operational_coverage_enabled, original) end)
    at = DateTime.utc_now()

    Application.put_env(:sentinel, :operational_coverage_enabled, false)
    assert Coverage.observe("queue-test", "crossings", 1, "a", at, 0) == nil
    assert Coverage.invalidate("queue-test", "crossings", at) == :ok

    Application.put_env(:sentinel, :operational_coverage_enabled, true)
    assert Coverage.observe("queue-test", "crossings", 1, "a", at, 0) == :ok
    pid = Process.whereis(Coverage)
    _ = :sys.get_state(pid)
    :ok = :sys.suspend(pid)

    try do
      for _ <- 1..256 do
        GenServer.cast(pid, {:observe, "queue-test", "crossings", 1, "a", at, 0})
      end

      assert Coverage.observe("queue-test", "crossings", 1, "a", at, 0) == :dropped
    after
      :ok = :sys.resume(pid)
    end

    _ = :sys.get_state(pid)
  end

  @tag :capture_log
  test "wall clock discontinuities leave gaps and failed persistence is not replayed" do
    owner = self()
    at = DateTime.utc_now()

    pid =
      start_supervised!(
        {Coverage,
         name: nil,
         persist: fn camera, kind, revision, first, last ->
           send(owner, {:persist, camera, kind, revision, first, last})
           {:error, :unavailable}
         end}
      )

    for {wall, monotonic} <- [{0, 0}, {100, 100}, {-100, 200}, {10_000, 300}] do
      GenServer.cast(
        pid,
        {:observe, "clock-test", "areas", 1, "a", DateTime.add(at, wall, :millisecond), monotonic}
      )
    end

    send(pid, :flush)
    _ = :sys.get_state(pid)
    ending = DateTime.add(at, 100, :millisecond)
    assert_receive {:persist, "clock-test", "areas", 1, ^at, ^ending}
    refute_received {:persist, _, _, _, _, _}

    send(pid, :flush)
    _ = :sys.get_state(pid)
    refute_received {:persist, _, _, _, _, _}
  end
end
