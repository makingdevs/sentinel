defmodule Sentinel.AreaCaptures.Persistence do
  @moduledoc "Serializes each camera/zone transition and coordinates private files with DB commits."
  alias Sentinel.AreaCaptures
  alias Sentinel.AreaCaptures.{Arrivals, Encoder, Machine, Storage}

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

        {arrivals, action} = arrival_action(action, episode, memory, packet, area)

        with {:ok, saved} <- apply_action(action, episode, packet, area, key) do
          arrivals =
            if action == :open,
              do: Arrivals.new(occupancy(area.counts), packet.at),
              else: arrivals

          {:ok,
           {%{machine: machine, arrivals: arrivals, episode_id: saved && saved.id}, action, saved}}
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

  defp apply_action(:capture, episode, packet, area, key) do
    capture_key =
      :crypto.hash(
        :sha256,
        :erlang.term_to_binary(
          {episode.id, packet.generation, packet.epoch, packet.revision, packet.observation,
           packet.at}
        )
      )
      |> Base.encode16(case: :lower)

    with {:ok, _image} <- save_additional(episode, packet, area, key, capture_key) do
      AreaCaptures.seen(episode, packet.at)
    end
  end

  defp apply_action(:seen, episode, packet, _area, _key),
    do: AreaCaptures.seen(episode, packet.at)

  defp apply_action(:close, episode, packet, _area, _key),
    do: AreaCaptures.close(episode, packet.at)

  defp apply_action(:none, episode, _packet, _area, _key), do: {:ok, episode}

  defp arrival_action(:seen, episode, memory, packet, area) do
    arrivals =
      case memory do
        %{episode_id: id, arrivals: arrivals} when id == episode.id and not is_nil(arrivals) ->
          arrivals

        _ ->
          latest = AreaCaptures.latest_image(episode)
          Arrivals.new(occupancy(latest.counts), latest.captured_at)
      end

    {arrivals, capture?} =
      Arrivals.observe(arrivals, occupancy(area.counts), packet,
        confirmation_ms: AreaCaptures.config(:confirmation_ms, 2_000),
        decrease_confirmation_ms: AreaCaptures.config(:decrease_confirmation_ms, 5_000),
        confirmation_samples: AreaCaptures.config(:confirmation_samples, 3),
        min_interval_ms: AreaCaptures.config(:min_interval_ms, 10_000),
        max_gap_ms: Sentinel.Detection.get(:max_box_age_ms, 500)
      )

    {arrivals, if(capture?, do: :capture, else: :seen)}
  end

  defp arrival_action(:none, %{id: id}, %{episode_id: id, arrivals: arrivals}, _packet, %{
         state: :occupied
       }),
       do: {arrivals, :none}

  defp arrival_action(action, %{id: id}, %{episode_id: id, arrivals: arrivals}, _packet, _area)
       when action == :none and not is_nil(arrivals),
       do: {Arrivals.reset(arrivals), action}

  defp arrival_action(action, _episode, _memory, _packet, _area), do: {nil, action}
  defp occupancy(counts), do: counts |> Map.values() |> Enum.sum()

  defp save_additional(episode, packet, area, key, capture_key) do
    case AreaCaptures.image_by_key(capture_key) do
      nil ->
        with {:ok, jpeg} <- Encoder.encode(packet), :ok <- Storage.write(key, jpeg) do
          AreaCaptures.insert_image(%{
            episode_id: episode.id,
            capture_key: capture_key,
            captured_at: packet.at,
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

      image ->
        {:ok, image}
    end
  end

  defp finish({:ok, {_memory, action, episode}} = result, _key) do
    if action in [:open, :capture, :close] and episode do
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
