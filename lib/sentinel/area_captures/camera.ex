defmodule Sentinel.AreaCaptures.Camera do
  @moduledoc "One supervised area observer, with reconnect and progress watchdog independent of viewers."
  use GenServer, restart: :temporary
  alias Sentinel.AreaCaptures

  def start_link(opts) do
    zones = Keyword.fetch!(opts, :zones)

    GenServer.start_link(__MODULE__, opts,
      name: {:via, Registry, {Sentinel.AreaCaptures.CameraRegistry, zones.camera_id}}
    )
  end

  def status(pid) do
    GenServer.call(pid, :status, 1_000)
  catch
    :exit, {reason, {GenServer, :call, _}}
    when reason in [:timeout, :noproc, :normal, :shutdown] ->
      :error
  end

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)

    state = %{
      zones: Keyword.fetch!(opts, :zones),
      status: :loading,
      runner: AreaCaptures.config(:pipeline_module, Sentinel.AreaCaptures.Pipeline),
      pipeline: nil,
      monitor: nil,
      attempt: 0,
      timer: nil,
      last_progress: now()
    }

    Process.send_after(self(), :watchdog, 5_000)
    {:ok, state, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state), do: {:noreply, connect(state)}

  @impl true
  def handle_call(:status, _from, state) do
    stats = AreaCaptures.Writer.stats()
    saturated? = stats.capacity > 0 and stats.queued >= stats.capacity
    {:reply, if(saturated?, do: :saturated, else: state.status), state}
  end

  @impl true
  def handle_info({:connect, token}, %{timer: token} = state),
    do: {:noreply, connect(%{state | timer: nil})}

  def handle_info({:area_status, pid, :error}, %{pipeline: pid} = state),
    do: {:noreply, disconnect(state)}

  def handle_info({:area_status, pid, status}, %{pipeline: pid} = state),
    do: {:noreply, publish(state, status)}

  def handle_info({:area_progress, pid}, %{pipeline: pid} = state),
    do: {:noreply, %{state | last_progress: now(), attempt: 0}}

  def handle_info({:area_error, pid, _}, %{pipeline: pid} = state),
    do: {:noreply, disconnect(state)}

  def handle_info({:DOWN, ref, :process, _pid, _}, %{monitor: ref} = state),
    do: {:noreply, retry(%{state | pipeline: nil, monitor: nil})}

  def handle_info(:watchdog, state) do
    Process.send_after(self(), :watchdog, 5_000)
    timeout = if state.status == :loading, do: 130_000, else: 30_000

    state =
      if state.pipeline != nil and now() - state.last_progress > timeout,
        do: disconnect(state),
        else: state

    {:noreply, state}
  end

  def handle_info(_, state), do: {:noreply, state}

  defp connect(state) do
    with {:ok, url} <- Sentinel.Monitoring.source_url(state.zones.camera_id, "secundaria"),
         {:ok, _supervisor, pipeline} <-
           state.runner.start(%{
             owner: self(),
             source_url: url,
             zones: state.zones,
             camera_id: state.zones.camera_id,
             engine: state.zones.capture_engine,
             generation: Ecto.UUID.generate()
           }) do
      publish(
        %{state | pipeline: pipeline, monitor: Process.monitor(pipeline), last_progress: now()},
        :loading
      )
    else
      _ -> retry(state)
    end
  end

  defp disconnect(state) do
    if state.monitor, do: Process.demonitor(state.monitor, [:flush])
    stop_pipeline(state)
    retry(%{state | pipeline: nil, monitor: nil})
  end

  defp retry(%{timer: token} = state) when token != nil, do: state

  defp retry(state) do
    token = make_ref()

    delay =
      min(
        30_000,
        AreaCaptures.config(:reconnect_ms, 1_000) * Integer.pow(2, min(state.attempt, 5))
      )

    Process.send_after(self(), {:connect, token}, delay)
    publish(%{state | timer: token, attempt: state.attempt + 1}, :error)
  end

  defp publish(%{status: status} = state, status), do: state

  defp publish(state, status) do
    Phoenix.PubSub.broadcast(
      Sentinel.PubSub,
      "area_capture_status",
      {:area_status, state.zones.camera_id, status}
    )

    %{state | status: status}
  end

  @impl true
  def terminate(_, state), do: stop_pipeline(state)

  defp stop_pipeline(%{pipeline: nil}), do: :ok

  defp stop_pipeline(state) do
    state.runner.stop(state.pipeline)
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown, :timeout] -> :ok
  end

  defp now, do: System.monotonic_time(:millisecond)
end
