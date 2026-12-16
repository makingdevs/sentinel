defmodule Sentinel.Monitoring.FileStorage do
  @moduledoc "Atomic publication of complete HLS manifests and segments."
  @behaviour Membrane.HTTPAdaptiveStream.Storage
  @enforce_keys [:directory]
  defstruct [
    :directory,
    :object_prefix,
    :owner,
    :generation,
    storage_options: [],
    published: MapSet.new()
  ]

  @impl true
  def init(config), do: config

  @impl true
  def store(_parent, name, contents, _metadata, _context, %{object_prefix: prefix} = state)
      when is_binary(prefix) do
    contents = IO.iodata_to_binary(contents)

    with :ok <- ready_manifest(name, contents, state),
         :ok <- Sentinel.MediaStorage.write(:hls, prefix <> name, contents, state.storage_options) do
      if Path.extname(name) == ".m4s" and is_pid(state.owner),
        do: send(state.owner, {:media_published, state.generation})

      {:ok, %{state | published: MapSet.put(state.published, name)}}
    else
      error -> {error, state}
    end
  end

  def store(_parent, name, contents, _metadata, _context, state) do
    path = Path.join(state.directory, name)
    temporary = path <> ".pending"

    result =
      with :ok <- File.write(temporary, contents, [:binary]), do: File.rename(temporary, path)

    {result, state}
  end

  @impl true
  def remove(_parent, name, _context, %{object_prefix: prefix} = state)
      when is_binary(prefix) do
    result =
      case Sentinel.MediaStorage.delete(:hls, prefix <> name, state.storage_options) do
        :ok ->
          :ok

        {:error, _} ->
          case Sentinel.MediaStorage.Cleanup.enqueue(:hls, prefix <> name, state.storage_options) do
            {:ok, _} -> :ok
            {:error, _} = error -> error
          end
      end

    {result, %{state | published: MapSet.delete(state.published, name)}}
  end

  def remove(_parent, name, _context, state) do
    result =
      case File.rm(Path.join(state.directory, name)) do
        {:error, :enoent} -> :ok
        result -> result
      end

    {result, state}
  end

  defp ready_manifest(name, contents, state) do
    if Path.extname(name) == ".m3u8" do
      lines =
        contents
        |> String.split("\n")
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))

      attributes =
        Regex.scan(~r/URI="([^"]+)"/, contents, capture: :all_but_first) |> List.flatten()

      references = Enum.filter(lines ++ attributes, &(Path.extname(&1) in [".mp4", ".m4s"]))

      if Enum.all?(references, &MapSet.member?(state.published, &1)),
        do: :ok,
        else: {:error, :unpublished_segment}
    else
      :ok
    end
  end
end
