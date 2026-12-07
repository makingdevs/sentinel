defmodule Sentinel.TestMediaProcess do
  use GenServer, restart: :temporary

  def start_link(options), do: GenServer.start_link(__MODULE__, options)

  @impl true
  def init(options) do
    send(Application.fetch_env!(:sentinel, :media_test_owner), {:media_started, self(), options})
    {:ok, options}
  end

  @impl true
  def handle_info({:zones_changed, zones}, state) do
    send(Application.fetch_env!(:sentinel, :media_test_owner), {:media_zones, self(), zones})
    {:noreply, Map.put(state, :zones, zones)}
  end
end
