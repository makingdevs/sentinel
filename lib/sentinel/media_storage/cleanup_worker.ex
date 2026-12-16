defmodule Sentinel.MediaStorage.CleanupWorker do
  @moduledoc false
  use GenServer
  require Logger

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: __MODULE__)

  @impl true
  def init(_options) do
    Process.send_after(self(), :drain, 15_000)
    {:ok, nil}
  end

  @impl true
  def handle_info(:drain, state) do
    results = Sentinel.MediaStorage.Cleanup.drain()

    if Enum.any?(results, &match?({_, {:error, reason}} when reason != :more_objects, &1)) do
      Logger.warning("Media deletion remains pending; inspect media_deletions")
    end

    Process.send_after(self(), :drain, 15_000)
    {:noreply, state}
  end
end
