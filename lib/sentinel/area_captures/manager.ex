defmodule Sentinel.AreaCaptures.Manager do
  @moduledoc "Owns a single analytics process per enabled rule, independently of HLS viewers."
  use GenServer
  alias Sentinel.DetectionZones
  alias Sentinel.AreaCaptures.Camera

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def sync, do: GenServer.call(__MODULE__, :sync)

  def status(camera_id) do
    case Process.whereis(__MODULE__) do
      nil -> :disabled
      _ -> GenServer.call(__MODULE__, {:status, camera_id})
    end
  catch
    :exit, {reason, {GenServer, :call, _}}
    when reason in [:timeout, :noproc, :normal, :shutdown] ->
      :error
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    # A manager crash can leave children in the preceding DynamicSupervisor.
    # Restart their sessions rather than adopt an unknown/stale rule revision.
    for {_, pid, _, _} <- DynamicSupervisor.which_children(Sentinel.AreaCaptures.Cameras),
        do: DynamicSupervisor.terminate_child(Sentinel.AreaCaptures.Cameras, pid)

    Phoenix.PubSub.subscribe(Sentinel.PubSub, "area_capture_settings")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "camera_catalog")
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "visitor_rules")
    send(self(), :sync)

    {:ok,
     %{
       children: %{},
       capacity: MapSet.new(),
       max: Keyword.get(opts, :max_cameras, Sentinel.AreaCaptures.config(:max_cameras, 2))
     }}
  end

  @impl true
  def handle_call(:sync, _from, state), do: {:reply, :ok, reconcile(state)}

  def handle_call({:status, id}, _from, state) do
    status =
      case Map.get(state.children, id) do
        nil ->
          cond do
            MapSet.member?(state.capacity, id) -> :capacity
            true -> :disabled
          end

        %{pid: pid} ->
          Camera.status(pid)
      end

    {:reply, status, state}
  end

  @impl true
  def handle_info(:sync, state) do
    Process.send_after(self(), :sync, 5_000)
    {:noreply, reconcile(state)}
  end

  def handle_info({:area_settings_changed, _id}, state), do: {:noreply, reconcile(state)}
  def handle_info({:camera_changed, _id}, state), do: {:noreply, reconcile(state)}

  def handle_info({:camera_sources_changed, id}, state) do
    {child, children} = Map.pop(state.children, id)

    stop_child(child)

    {:noreply, reconcile(%{state | children: children})}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    children =
      Map.reject(state.children, fn {id, child} ->
        if child.pid == pid do
          Phoenix.PubSub.broadcast(
            Sentinel.PubSub,
            "area_capture_status",
            {:area_status, id, :loading}
          )

          true
        else
          false
        end
      end)

    {:noreply, reconcile(%{state | children: children})}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp reconcile(state) do
    pause = Sentinel.MediaStorage.Pause.current()

    if pause,
      do:
        Sentinel.MediaStorage.Pause.begin(
          :area_captures,
          pause,
          Sentinel.AreaCaptures.Writer.stats()
        )

    rules = if pause, do: [], else: DetectionZones.capture_sets()
    wanted = Map.new(rules, &{&1.camera_id, &1})

    children =
      Enum.reduce(state.children, state.children, fn {id, child}, children ->
        cond do
          not Map.has_key?(wanted, id) or wanted[id].revision != child.revision ->
            stop_child(child)
            Map.delete(children, id)

          true ->
            children
        end
      end)

    {children, capacity} =
      Enum.reduce(rules, {children, MapSet.new()}, fn rule, {children, capacity} ->
        cond do
          Map.has_key?(children, rule.camera_id) ->
            {children, capacity}

          map_size(children) >= state.max ->
            {children, MapSet.put(capacity, rule.camera_id)}

          true ->
            case DynamicSupervisor.start_child(
                   Sentinel.AreaCaptures.Cameras,
                   {Camera, zones: rule}
                 ) do
              {:ok, pid} ->
                {Map.put(children, rule.camera_id, %{
                   pid: pid,
                   revision: rule.revision,
                   ref: Process.monitor(pid)
                 }), capacity}

              {:error, {:already_started, pid}} ->
                {Map.put(children, rule.camera_id, %{
                   pid: pid,
                   revision: rule.revision,
                   ref: Process.monitor(pid)
                 }), capacity}

              {:error, _} ->
                {children, MapSet.put(capacity, rule.camera_id)}
            end
        end
      end)

    if pause,
      do:
        Sentinel.MediaStorage.Pause.acknowledge(
          :area_captures,
          pause,
          Sentinel.AreaCaptures.Writer.stats()
        )

    %{state | children: children, capacity: capacity}
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> state
  end

  defp stop_child(nil), do: nil

  defp stop_child(child) do
    Process.demonitor(child.ref, [:flush])
    DynamicSupervisor.terminate_child(Sentinel.AreaCaptures.Cameras, child.pid)
  end

  @impl true
  def terminate(_reason, state) do
    for {_id, child} <- state.children,
        do: DynamicSupervisor.terminate_child(Sentinel.AreaCaptures.Cameras, child.pid)

    :ok
  end
end
