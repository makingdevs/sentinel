defmodule Sentinel.Analytics.Supervisor do
  @moduledoc "Shared autonomous analytics infrastructure; independent of either domain's consumers."
  use Supervisor
  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    Supervisor.init(
      [
        {Registry, keys: :unique, name: Sentinel.Analytics.Registry},
        {DynamicSupervisor, strategy: :one_for_one, name: Sentinel.Analytics.Feeds},
        {DynamicSupervisor, strategy: :one_for_one, name: Sentinel.Analytics.Subscriptions}
      ],
      strategy: :rest_for_one
    )
  end
end
