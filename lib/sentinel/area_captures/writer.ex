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

    if slot do
      wake(table)

      packet = %{
        packet
        | payload: :binary.copy(packet.payload),
          areas: Enum.map(packet.areas, &Map.put(&1, :episode_key, Ecto.UUID.generate()))
      }

      :ets.insert(table, {{:job, slot}, sequence, packet})
      wake(table)
      :ok
    else
      Sentinel.OperationalReports.Coverage.invalidate(packet.camera_id, "areas", packet.at)
      metric(table, :saturated)
      {:error, :saturated}
    end
  rescue
    ArgumentError ->
      Sentinel.OperationalReports.Coverage.invalidate(packet.camera_id, "areas", packet.at)
      {:error, :unavailable}
  end

  # Keep one notification outstanding while draining, including IO and retry waits.
  # A dead notifier can be replaced by a later producer without losing its wakeup.
  defp wake(table) do
    case :ets.insert_new(table, {:draining, self()}) do
      true ->
        send(:ets.lookup_element(table, :owner, 2), :drain)

      false ->
        case :ets.lookup(table, :draining) do
          [{:draining, notifier}] ->
            if not Process.alive?(notifier) do
              :ets.delete_object(table, {:draining, notifier})
              wake(table)
            end

          [] ->
            wake(table)
        end
    end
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
        if :ets.match_object(state.table, {{:job, :_}, :_, :_}) != [], do: wake(state.table)
        {:noreply, state}

      [{key, _, {:selecting, producer}} | _] ->
        if Process.alive?(producer) do
          Process.send_after(self(), :drain, 10)
        else
          :ets.delete(state.table, key)
          send(self(), :drain)
        end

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

  defp run({key, _sequence, packet} = job, attempt, state) do
    state = monitor_source(state, packet.source)
    {result, memory} = process_packet(packet, state)
    state = %{state | memory: memory}

    case result do
      :ok ->
        :ets.delete(state.table, key)
        send(self(), :drain)
        {:noreply, state}

      {:error, _} ->
        metric(state.table, :failures)

        if attempt < 2 do
          Process.send_after(
            self(),
            {:retry, job, attempt + 1},
            state.retry_ms * Integer.pow(2, attempt)
          )

          {:noreply, %{state | waiting: key}}
        else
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
    end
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
          if action in [:open, :capture], do: metric(state.table, :saved)
          {:cont, {:ok, Map.put(memory, key, Map.put(next, :source, packet.source))}}

        {:error, _} = error ->
          {:halt, {error, memory}}
      end
    end)
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error, ArgumentError, ErlangError] ->
      {{:error, error.__struct__}, state.memory}
  end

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
