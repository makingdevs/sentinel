defmodule Sentinel.AreaCaptures.Writer do
  @moduledoc "Finite frame admission before messaging; ordered IO and three attempts outside media callbacks."
  use GenServer
  require Logger
  alias Sentinel.AreaCaptures
  alias Sentinel.AreaCaptures.Persistence
  @table __MODULE__

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def enqueue(packet, table \\ @table) do
    capacity = :ets.lookup_element(table, :capacity, 2)
    sequence = System.unique_integer([:monotonic, :positive])

    slot =
      Enum.find(
        1..capacity,
        &:ets.insert_new(table, {{:job, &1}, sequence, {:selecting, self()}})
      )

    admit_packet(slot, packet, table, sequence)
  rescue
    ArgumentError ->
      Sentinel.OperationalReports.Coverage.invalidate(packet.camera_id, "areas", packet.at)
      {:error, :unavailable}
  end

  defp admit_packet(nil, packet, table, _sequence) do
    Sentinel.OperationalReports.Coverage.invalidate(packet.camera_id, "areas", packet.at)
    metric(table, :saturated)
    {:error, :saturated}
  end

  defp admit_packet(slot, packet, table, sequence) do
    wake(table)

    packet = %{
      packet
      | payload: :binary.copy(packet.payload),
        areas: Enum.map(packet.areas, &Map.put(&1, :episode_key, Ecto.UUID.generate()))
    }

    :ets.insert(table, {{:job, slot}, sequence, packet})
    wake(table)
    :ok
  end

  # Keep one notification outstanding while draining, including IO and retry waits.
  # A dead notifier can be replaced by a later producer without losing its wakeup.
  defp wake(table) do
    claim_drain(:ets.insert_new(table, {:draining, self()}), table)
  end

  defp claim_drain(true, table), do: send(:ets.lookup_element(table, :owner, 2), :drain)
  defp claim_drain(false, table), do: recover_notifier(:ets.lookup(table, :draining), table)

  defp recover_notifier([], table), do: wake(table)

  defp recover_notifier([{:draining, notifier}], table),
    do: replace_notifier(Process.alive?(notifier), notifier, table)

  defp replace_notifier(true, _notifier, _table), do: nil

  defp replace_notifier(false, notifier, table) do
    :ets.delete_object(table, {:draining, notifier})
    wake(table)
  end

  def stats(table \\ @table) do
    values =
      Map.new([:saved, :failures, :saturated, :discarded], fn key ->
        {key,
         case :ets.lookup(table, {:metric, key}) do
           [{_, n}] -> n
           [] -> 0
         end}
      end)

    Map.merge(values, %{
      queued: :ets.select_count(table, [{{{:job, :_}, :_, :_}, [], [true]}]),
      capacity: :ets.lookup_element(table, :capacity, 2)
    })
  rescue
    ArgumentError -> %{saved: 0, failures: 0, saturated: 0, discarded: 0, queued: 0, capacity: 0}
  end

  @impl true
  def init(opts) do
    table = Keyword.get(opts, :table, @table)
    :ets.new(table, [:named_table, :public, :set, write_concurrency: true])

    :ets.insert(table, [
      {:owner, self()},
      {:capacity,
       max(
         1,
         min(
           Keyword.get(opts, :capacity, AreaCaptures.config(:queue_capacity, 8)),
           128
         )
       )}
    ])

    {:ok,
     %{
       table: table,
       process: Keyword.get(opts, :process, &Persistence.process/3),
       retry_ms: Keyword.get(opts, :retry_ms, 1_000),
       waiting: nil,
       memory: %{},
       monitors: %{}
     }}
  end

  @impl true
  def handle_info(:drain, %{waiting: waiting} = state) when waiting != nil, do: {:noreply, state}

  def handle_info(:drain, state) do
    :ets.insert(state.table, {:draining, self()})

    case :ets.match_object(state.table, {{:job, :_}, :_, :_}) |> Enum.sort_by(&elem(&1, 1)) do
      [] ->
        :ets.delete(state.table, :draining)
        # A producer may have published between the empty check and flag release.
        wake_pending(:ets.match_object(state.table, {{:job, :_}, :_, :_}), state.table)
        {:noreply, state}

      [{key, _, {:selecting, producer}} | _] ->
        await_selection(Process.alive?(producer), key, state.table)

        {:noreply, state}

      [job | _] ->
        run(job, 0, state)
    end
  end

  def handle_info({:retry, job, attempt}, state), do: run(job, attempt, %{state | waiting: nil})

  def handle_info({:DOWN, ref, :process, source, _}, state) do
    memory = Map.reject(state.memory, fn {_, %{source: pid}} -> pid == source end)
    {:noreply, %{state | memory: memory, monitors: Map.delete(state.monitors, ref)}}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp wake_pending([], _table), do: nil
  defp wake_pending(_jobs, table), do: wake(table)

  defp await_selection(true, _key, _table), do: Process.send_after(self(), :drain, 10)

  defp await_selection(false, key, table) do
    :ets.delete(table, key)
    send(self(), :drain)
  end

  defp run({_key, _sequence, packet} = job, attempt, state) do
    state = monitor_source(state, packet.source)
    {result, memory} = process_packet(packet, state)
    state = %{state | memory: memory}

    finish_job(result, job, attempt, state)
  end

  defp finish_job(:ok, {key, _, _}, _attempt, state) do
    :ets.delete(state.table, key)
    send(self(), :drain)
    {:noreply, state}
  end

  defp finish_job({:error, _}, job, attempt, state) do
    metric(state.table, :failures)
    retry_job(job, attempt, state)
  end

  defp retry_job({key, _, _} = job, attempt, state) when attempt < 2 do
    Process.send_after(
      self(),
      {:retry, job, attempt + 1},
      state.retry_ms * Integer.pow(2, attempt)
    )

    {:noreply, %{state | waiting: key}}
  end

  defp retry_job({key, _, packet}, _attempt, state) do
    :ets.delete(state.table, key)
    Sentinel.OperationalReports.Coverage.invalidate(packet.camera_id, "areas", packet.at)
    metric(state.table, :discarded)

    Phoenix.PubSub.broadcast(
      Sentinel.PubSub,
      "area_captures",
      {:area_capture, :failed, packet.camera_id}
    )

    Logger.warning("Area capture discarded after three failed writes",
      camera_id: packet.camera_id
    )

    send(self(), :drain)
    memory = Map.reject(state.memory, fn {{camera, _}, _} -> camera == packet.camera_id end)
    {:noreply, %{state | memory: memory}}
  end

  defp process_packet(packet, state) do
    ids = Enum.map(packet.areas, & &1.zone.id)

    memory =
      Map.reject(state.memory, fn {{camera, zone}, _} ->
        camera == packet.camera_id and zone not in ids
      end)

    Enum.reduce_while(packet.areas, {:ok, memory}, fn area, {_, memory} ->
      key = {packet.camera_id, area.zone.id}
      previous = Map.get(memory, key)

      case state.process.(packet, area, previous) do
        {:ok, {next, action, _episode}} ->
          count_saved(action, state.table)
          {:cont, {:ok, Map.put(memory, key, Map.put(next, :source, packet.source))}}

        {:error, _} = error ->
          {:halt, {error, memory}}
      end
    end)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, ArgumentError, ErlangError] ->
      {{:error, error.__struct__}, state.memory}
  end

  defp count_saved(action, table) when action in [:open, :capture], do: metric(table, :saved)
  defp count_saved(_action, _table), do: nil

  defp monitor_source(state, source) do
    if source in Map.values(state.monitors) do
      state
    else
      %{state | monitors: Map.put(state.monitors, Process.monitor(source), source)}
    end
  end

  defp metric(table, key) do
    :ets.update_counter(table, {:metric, key}, {2, 1}, {{:metric, key}, 0})
    :telemetry.execute([:sentinel, :area_captures, :write], %{key => 1}, %{})
  end
end
