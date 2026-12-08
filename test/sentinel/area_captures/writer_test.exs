defmodule Sentinel.AreaCaptures.WriterTest do
  use ExUnit.Case, async: false
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.AreaCaptures.Writer

  test "finite admission, later admission and frozen frame" do
    owner = self()

    process = fn packet, _area, _memory ->
      send(owner, {:processing, packet.payload})

      receive do
        :finish -> :ok
      end

      {:ok, {%{}, :none, nil}}
    end

    pid =
      start_supervised!(
        {Writer, name: :area_test_writer, table: :area_test_jobs, capacity: 1, process: process}
      )

    p = packet_fixture()
    assert :ok = Writer.enqueue(p, :area_test_jobs)
    assert_receive {:processing, payload}
    assert payload == p.payload
    assert {:error, :saturated} = Writer.enqueue(p, :area_test_jobs)
    assert Writer.stats(:area_test_jobs).queued == 1
    send(pid, :finish)
    _ = :sys.get_state(pid)
    assert :ok = Writer.enqueue(p, :area_test_jobs)
    assert_receive {:processing, _}
    send(pid, :finish)
    _ = :sys.get_state(pid)
    assert Writer.stats(:area_test_jobs).queued == 0
    assert Writer.stats(:area_test_jobs).saturated == 1
  end

  @tag :capture_log
  test "three finite attempts release slot and broadcast failure" do
    owner = self()

    process = fn _packet, _area, _memory ->
      send(owner, :attempt)
      {:error, :disk_full}
    end

    start_supervised!(
      {Writer,
       name: :area_test_writer, table: :area_test_jobs, capacity: 1, process: process, retry_ms: 0}
    )

    Phoenix.PubSub.subscribe(Sentinel.PubSub, "area_captures")
    p = packet_fixture()
    assert :ok = Writer.enqueue(p, :area_test_jobs)
    assert_receive :attempt
    assert_receive :attempt
    assert_receive :attempt
    assert_receive {:area_capture, :failed, _}
    assert Writer.stats(:area_test_jobs).failures == 3
    assert Writer.stats(:area_test_jobs).discarded == 1
    assert Writer.stats(:area_test_jobs).queued == 0
    refute_receive :attempt
  end

  test "sustained admission keeps the mailbox bounded and drains every admitted frame" do
    owner = self()

    process = fn packet, _area, _memory ->
      send(owner, {:processing, packet.observation})

      receive do
        :finish -> {:ok, {%{}, :none, nil}}
      end
    end

    pid =
      start_supervised!(
        {Writer, name: :area_test_writer, table: :area_test_jobs, capacity: 2, process: process}
      )

    p = packet_fixture(%{observation: 0})
    assert :ok = Writer.enqueue(p, :area_test_jobs)
    assert_receive {:processing, 0}

    for n <- 1..200 do
      assert :ok = Writer.enqueue(%{p | observation: n}, :area_test_jobs)
      send(pid, :finish)
      assert_receive {:processing, ^n}
      {:message_queue_len, count} = Process.info(pid, :message_queue_len)
      assert count <= 2
    end

    send(pid, :finish)
    _ = :sys.get_state(pid)
    assert Writer.stats(:area_test_jobs).queued == 0
    # Work arriving after idle must wake the writer again.
    assert :ok = Writer.enqueue(%{p | observation: 201}, :area_test_jobs)
    assert_receive {:processing, 201}
    send(pid, :finish)
    _ = :sys.get_state(pid)
    assert Writer.stats(:area_test_jobs).queued == 0
  end
end
