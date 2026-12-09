defmodule Sentinel.AreaCaptures.Pipeline do
  @moduledoc "Independent areas lease on a shared autonomous camera/source/engine pipeline."
  def start(options), do: Sentinel.Analytics.Subscription.start(:areas, options)
  def stop(pid), do: Sentinel.Analytics.Subscription.stop(pid)
end
