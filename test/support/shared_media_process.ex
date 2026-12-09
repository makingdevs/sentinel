defmodule Sentinel.TestSharedMediaProcess do
  @moduledoc false
  use GenServer, restart: :temporary
  def start_link(options), do: GenServer.start_link(__MODULE__, options)
  @impl true
  def init(options) do
    owner = Application.fetch_env!(:sentinel, :shared_media_test_owner)
    send(owner, {:shared_media_started, self(), options})
    {:ok, Map.put(options, :owner_ref, Process.monitor(options.owner))}
  end

  @impl true
  def handle_info({:analytics_config, config}, state) do
    send(
      Application.fetch_env!(:sentinel, :shared_media_test_owner),
      {:shared_media_config, self(), config}
    )

    {:noreply, Map.merge(state, config)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{owner_ref: ref} = state),
    do: {:stop, :normal, state}
end
