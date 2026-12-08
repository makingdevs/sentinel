defmodule Sentinel.AreaCaptures.Supervisor do
  @moduledoc false
  use Supervisor
  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [
      {Registry, keys: :unique, name: Sentinel.AreaCaptures.Registry},
      {Registry, keys: :unique, name: Sentinel.AreaCaptures.CameraRegistry},
      Sentinel.AreaCaptures.Writer,
      {DynamicSupervisor, strategy: :one_for_one, name: Sentinel.AreaCaptures.Cameras}
    ]

    children =
      if Sentinel.AreaCaptures.config(:start_manager, true),
        do: children ++ [Sentinel.AreaCaptures.Manager],
        else: children

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
