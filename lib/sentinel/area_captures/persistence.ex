defmodule Sentinel.AreaCaptures.Persistence do
  @moduledoc "Serializes each camera/zone transition and coordinates private files with DB commits."
  alias Sentinel.AreaCaptures
  alias Sentinel.AreaCaptures.{Encoder, Machine, Storage}

  def process(packet, area, memory, opts \\ []) do
    transact = Keyword.get(opts, :transact, &AreaCaptures.with_zone_lock/3)
    process_with_key(packet, area, memory, Storage.new_key(), transact)
  end

  defp process_with_key(packet, area, memory, key, transact) do
    result =
      transact.(packet.camera_id, area.zone.id, fn ->
        episode = AreaCaptures.open_episode(packet.camera_id, area.zone.id)
        machine = hydrate(memory, episode)

        context =
          {packet.source, packet.generation, packet.revision, packet.epoch, packet.width,
           packet.height}

        {machine, action} =
          Machine.observe(machine, area.state, packet.observed_at, context, packet.observation,
            absence_grace_ms: AreaCaptures.config(:absence_grace_ms, 10_000),
            max_gap_ms: Sentinel.Detection.get(:max_box_age_ms, 500)
          )

        with {:ok, saved} <- apply_action(action, episode, packet, area, key) do
          {:ok, {%{machine: machine, episode_id: saved && saved.id}, action, saved}}
        end
      end)

    finish(result, key)
  rescue
    error in Postgrex.Error ->
      Storage.delete(key)
      {:error, error.__struct__}

    error in DBConnection.ConnectionError ->
      # COMMIT may have succeeded: retain this file for offline reconciliation.
      {:error, error.__struct__}
  end

  defp hydrate(%{episode_id: id, machine: machine}, %{id: id}), do: machine
  defp hydrate(_, nil), do: Machine.new()
  defp hydrate(_, _episode), do: Machine.new(true)

  defp apply_action(:open, nil, packet, area, key) do
    case AreaCaptures.by_key(area.episode_key) do
      nil ->
        with {:ok, jpeg} <- Encoder.encode(packet),
             :ok <- Storage.write(key, jpeg) do
          AreaCaptures.insert_episode(%{
            camera_id: packet.camera_id,
            zone_id: area.zone.id,
            zone_name: area.zone.name,
            zone_revision: packet.revision,
            episode_key: area.episode_key,
            started_at: packet.at,
            last_seen_at: packet.at,
            snapshot_key: key,
            width: packet.width,
            height: packet.height,
            byte_size: byte_size(jpeg),
            quality: packet.quality,
            engine: packet.engine,
            generation: packet.generation,
            counts: Map.new(area.counts, fn {class, n} -> {to_string(class), n} end)
          })
        end

      episode ->
        {:ok, episode}
    end
  end

  defp apply_action(:seen, episode, packet, _area, _key),
    do: AreaCaptures.seen(episode, packet.at)

  defp apply_action(:close, episode, packet, _area, _key),
    do: AreaCaptures.close(episode, packet.at)

  defp apply_action(:none, episode, _packet, _area, _key), do: {:ok, episode}

  defp finish({:ok, {_memory, action, episode}} = result, _key) do
    if action in [:open, :close] and episode do
      Phoenix.PubSub.broadcast(
        Sentinel.PubSub,
        "area_captures",
        {:area_capture, action, episode.id}
      )
    end

    result
  end

  defp finish({:error, _} = error, key) do
    Storage.delete(key)
    error
  end
end
