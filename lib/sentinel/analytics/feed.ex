defmodule Sentinel.Analytics.Feed do
  @moduledoc "One autonomous decode/inference pipeline per exact camera/source/engine key. No raw-frame fan-out."
  use GenServer, restart: :temporary

  def key(role, options) do
    {camera, engine} =
      case role do
        :areas -> {options.camera_id, options.engine}
        :crossings -> {options.rule.camera_id, options.rule.engine}
      end

    {camera, engine, :crypto.hash(:sha256, options.source_url)}
  end

  def subscribe(role, options) do
    key = key(role, options)

    case DynamicSupervisor.start_child(
           Sentinel.Analytics.Feeds,
           {__MODULE__, key: key, options: options, subscriber: self()}
         ) do
      {:ok, feed} -> join(feed, role, options)
      {:error, {:already_started, feed}} -> join(feed, role, options)
      {:error, _} = error -> error
    end
  end

  defp join(feed, role, options) do
    case GenServer.call(feed, {:join, role, options}) do
      :ok -> {:ok, feed}
      error -> error
    end
  catch
    :exit, {reason, {GenServer, :call, _}}
    when reason in [:normal, :noproc, :shutdown, :timeout, :killed] ->
      {:error, :feed_unavailable}
  end

  def unsubscribe(feed) do
    GenServer.call(feed, :leave)
  catch
    :exit, {reason, {GenServer, :call, _}}
    when reason in [:normal, :noproc, :shutdown, :timeout, :killed] ->
      :ok
  end

  def start_link(opts) do
    key = Keyword.fetch!(opts, :key)

    GenServer.start_link(__MODULE__, opts,
      name: {:via, Registry, {Sentinel.Analytics.Registry, key}}
    )
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    {camera_id, engine, _} = Keyword.fetch!(opts, :key)
    options = Keyword.fetch!(opts, :options)

    runner =
      Application.get_env(:sentinel, :shared_analytics, [])
      |> Keyword.get(:pipeline_module, Sentinel.Analytics.Pipeline)

    {:ok,
     %{
       key: Keyword.fetch!(opts, :key),
       members: %{},
       starter_ref: Process.monitor(Keyword.fetch!(opts, :subscriber)),
       runner: runner,
       pipeline: nil,
       pipeline_ref: nil,
       status: :loading,
       options: %{
         owner: self(),
         camera_id: camera_id,
         engine: engine,
         source_url: options.source_url,
         generation: Ecto.UUID.generate(),
         zones: nil,
         rule: nil
       }
     }}
  end

  @impl true
  def handle_call({:join, role, options}, {pid, _}, state) do
    if Enum.any?(state.members, fn {_, member} -> member.role == role end) do
      {:reply, {:error, :role_in_use}, state}
    else
      demonitor(state.starter_ref)
      member = %{role: role, ref: Process.monitor(pid), config: config(role, options)}
      state = %{state | members: Map.put(state.members, pid, member), starter_ref: nil}

      case configure(state) do
        {:ok, state} ->
          send(pid, {:feed_status, self(), state.status})
          {:reply, :ok, state}

        {:error, state} ->
          {:stop, :normal, {:error, :pipeline_unavailable}, state}
      end
    end
  end

  def handle_call(:leave, {pid, _}, state), do: leave(pid, state, :call)

  @impl true
  def handle_info({:shared_status, pipeline, status}, %{pipeline: pipeline} = state) do
    Enum.each(state.members, fn {pid, _} -> send(pid, {:feed_status, self(), status}) end)
    {:noreply, %{state | status: status}}
  end

  def handle_info({:shared_progress, pipeline, role, count}, %{pipeline: pipeline} = state) do
    for {pid, %{role: ^role}} <- state.members, do: send(pid, {:feed_progress, self(), count})
    {:noreply, state}
  end

  def handle_info({:shared_error, pipeline, _}, %{pipeline: pipeline} = state),
    do: {:stop, :normal, state}

  def handle_info({:DOWN, ref, :process, _pid, _}, %{starter_ref: ref} = state),
    do: {:stop, :normal, state}

  def handle_info({:DOWN, ref, :process, _pid, _}, %{pipeline_ref: ref} = state),
    do: {:stop, :normal, %{state | pipeline: nil}}

  def handle_info({:DOWN, ref, :process, pid, _}, state) do
    case Map.get(state.members, pid) do
      %{ref: ^ref} -> leave(pid, state, :info)
      _ -> {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  defp demonitor(nil), do: :ok
  defp demonitor(ref), do: Process.demonitor(ref, [:flush])

  defp config(:areas, options), do: options.zones
  defp config(:crossings, options), do: options.rule

  defp configure(state) do
    config =
      Enum.reduce(state.members, %{zones: nil, rule: nil}, fn
        {_, %{role: :areas, config: zones}}, acc -> %{acc | zones: zones}
        {_, %{role: :crossings, config: rule}}, acc -> %{acc | rule: rule}
      end)

    options = Map.merge(state.options, config)

    if state.pipeline do
      send(state.pipeline, {:analytics_config, config})
      {:ok, %{state | options: options}}
    else
      case state.runner.start(options) do
        {:ok, _supervisor, pipeline} ->
          {:ok,
           %{
             state
             | options: options,
               pipeline: pipeline,
               pipeline_ref: Process.monitor(pipeline)
           }}

        {:error, _} ->
          {:error, state}
      end
    end
  end

  defp leave(pid, state, mode) do
    {member, members} = Map.pop(state.members, pid)
    if member, do: Process.demonitor(member.ref, [:flush])
    state = %{state | members: members}

    if map_size(members) == 0 do
      case mode do
        :call -> {:stop, :normal, :ok, state}
        :info -> {:stop, :normal, state}
      end
    else
      {:ok, state} = configure(state)

      case mode do
        :call -> {:reply, :ok, state}
        :info -> {:noreply, state}
      end
    end
  end

  @impl true
  def terminate(_, state) do
    stop_pipeline(state)
    unregister(state.key)
  end

  defp stop_pipeline(%{pipeline: nil}), do: :ok

  defp stop_pipeline(state) do
    state.runner.stop(state.pipeline)
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown, :timeout] -> :ok
  end

  defp unregister(key) do
    Registry.unregister(Sentinel.Analytics.Registry, key)
  rescue
    ArgumentError -> :ok
  end
end
