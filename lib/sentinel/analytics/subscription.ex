defmodule Sentinel.Analytics.Subscription do
  @moduledoc "Supervised role lease. Each camera controller retains its own status, reconnect and lifetime."
  use GenServer, restart: :temporary
  alias Sentinel.Analytics.Feed

  def start(role, options) when role in [:areas, :crossings] do
    case DynamicSupervisor.start_child(
           Sentinel.Analytics.Subscriptions,
           {__MODULE__, role: role, options: options}
         ) do
      {:ok, pid} -> {:ok, pid, pid}
      error -> error
    end
  end

  def stop(pid), do: DynamicSupervisor.terminate_child(Sentinel.Analytics.Subscriptions, pid)
  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    options = Keyword.fetch!(opts, :options)

    {:ok,
     %{
       role: Keyword.fetch!(opts, :role),
       options: options,
       owner: options.owner,
       owner_ref: Process.monitor(options.owner),
       feed: nil,
       feed_ref: nil
     }, {:continue, :join}}
  end

  @impl true
  def handle_continue(:join, state) do
    case Feed.subscribe(state.role, state.options) do
      {:ok, feed} -> {:noreply, %{state | feed: feed, feed_ref: Process.monitor(feed)}}
      {:error, _} -> {:stop, :normal, state}
    end
  end

  @impl true
  def handle_info({:feed_status, feed, status}, %{feed: feed} = state) do
    tag = if state.role == :areas, do: :area_status, else: :analytics_status
    send(state.owner, {tag, self(), status})
    {:noreply, state}
  end

  def handle_info({:feed_progress, feed, count}, %{feed: feed} = state) do
    case state.role do
      :areas -> send(state.owner, {:area_progress, self()})
      :crossings -> send(state.owner, {:analytics_progress, self(), count})
    end

    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state)
      when ref == state.owner_ref or ref == state.feed_ref,
      do: {:stop, :normal, state}

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def terminate(_, %{feed: nil}), do: :ok
  def terminate(_, state), do: Feed.unsubscribe(state.feed)
end
