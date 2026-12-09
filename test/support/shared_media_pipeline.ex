defmodule Sentinel.TestSharedMediaPipeline do
  @moduledoc false
  def start(options) do
    case DynamicSupervisor.start_child(
           Sentinel.TestSharedMediaSupervisor,
           {Sentinel.TestSharedMediaProcess, options}
         ) do
      {:ok, pid} -> {:ok, pid, pid}
      error -> error
    end
  end

  def stop(pid), do: GenServer.stop(pid, :normal)
end
