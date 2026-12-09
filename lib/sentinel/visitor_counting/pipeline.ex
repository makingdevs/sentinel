defmodule Sentinel.VisitorCounting.Pipeline do
  @moduledoc "Independent crossings lease on a shared autonomous camera/source/engine pipeline."
  def start(options), do: Sentinel.Analytics.Subscription.start(:crossings, options)
  def stop(pid), do: Sentinel.Analytics.Subscription.stop(pid)
end
