defmodule Sentinel.AreaCaptures.Source do
  @moduledoc "First live detector wins per camera until it terminates; Registry releases dead owners."
  @registry Sentinel.AreaCaptures.Registry

  def release(nil), do: :ok

  def release(camera_id) do
    Registry.unregister(@registry, camera_id)
  rescue
    ArgumentError -> :ok
  end

  def claim(nil), do: false

  def claim(camera_id) do
    case Registry.lookup(@registry, camera_id) do
      [{pid, _}] ->
        pid == self()

      [] ->
        case Registry.register(@registry, camera_id, nil) do
          {:ok, _} -> true
          {:error, {:already_registered, pid}} -> pid == self()
        end
    end
  rescue
    ArgumentError -> false
  end
end
