defmodule Sentinel.AreaCaptures do
  @moduledoc "Private, indefinitely retained area episodes, independent of crossing retention."
  import Ecto.Query
  alias Sentinel.Repo
  alias Sentinel.AreaCaptures.{Episode, Image}

  def config(key, default),
    do: Application.get_env(:sentinel, :area_captures, []) |> Keyword.get(key, default)

  def catalog_details(camera_ids) do
    sets =
      Repo.all(from s in Sentinel.DetectionZones.ZoneSet, where: s.camera_id in ^camera_ids)
      |> Map.new(&{&1.camera_id, &1})

    captures =
      Repo.all(
        from e in subquery(image_query(%{})),
          where: e.camera_id in ^camera_ids,
          group_by: e.camera_id,
          select: {e.camera_id, max(e.captured_at)}
      )
      |> Map.new()

    Map.new(camera_ids, fn id ->
      set = Map.get(sets, id, %Sentinel.DetectionZones.ZoneSet{camera_id: id})
      count = Enum.count(set.zones, & &1.enabled)

      status =
        cond do
          not set.capture_enabled -> :disabled
          count == 0 -> :no_areas
          true -> Sentinel.AreaCaptures.Manager.status(id)
        end

      {id,
       %{
         area_config: set,
         area_enabled: set.capture_enabled,
         area_count: count,
         area_status: status,
         area_last_capture: Map.get(captures, id)
       }}
    end)
  end

  def get_episode(id) when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807,
    do: Repo.get(Episode, id)

  def get_episode(id) when is_binary(id) do
    case Integer.parse(id) do
      {number, ""} -> get_episode(number)
      _ -> nil
    end
  end

  def get_episode(_), do: nil

  def open_episode(camera_id, zone_id),
    do:
      Repo.one(
        from e in Episode,
          where: e.camera_id == ^camera_id and e.zone_id == ^zone_id and is_nil(e.ended_at)
      )

  def by_key(key), do: Repo.get_by(Episode, episode_key: key)

  def with_zone_lock(camera_id, zone_id, fun) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "area:#{camera_id}:#{zone_id}"
      ])

      fun.()
    end)
  end

  @doc "Internal API: call under with_zone_lock/3. File ownership belongs to Persistence."
  def insert_episode(attrs), do: %Episode{} |> Episode.changeset(attrs) |> Repo.insert()

  def seen(episode, at) do
    at = observation_time(at, episode.last_seen_at)
    episode |> Episode.changeset(%{last_seen_at: at}) |> Repo.update()
  end

  def close(episode, at) do
    at = observation_time(at, episode.last_seen_at)
    episode |> Episode.changeset(%{ended_at: at}) |> Repo.update()
  end

  def list_episodes(filters \\ %{}, page \\ 1) do
    page = normalize_page(page)

    filters
    |> query()
    |> order_by([e], desc: e.started_at, desc: e.id)
    |> limit(24)
    |> offset(^((page - 1) * 24))
    |> Repo.all()
  end

  def count_episodes(filters \\ %{}), do: filters |> query() |> Repo.aggregate(:count)

  def stats do
    episodes =
      Repo.one(
        from e in Episode,
          select: %{
            episodes: count(e.id),
            bytes: coalesce(sum(e.byte_size), 0),
            open: filter(count(e.id), is_nil(e.ended_at))
          }
      )

    extra =
      Repo.one(
        from i in Image, select: %{images: count(i.id), bytes: coalesce(sum(i.byte_size), 0)}
      )

    episodes
    |> Map.update!(:bytes, &(&1 + extra.bytes))
    |> Map.put(:images, episodes.episodes + extra.images)
  end

  @doc "Additional immutable images; internal attributes only, under the zone lock."
  def insert_image(attrs), do: %Image{} |> Image.changeset(attrs) |> Repo.insert()
  def image_by_key(key), do: Repo.get_by(Image, capture_key: key)

  def latest_image(episode) do
    Repo.one(
      from i in Image,
        where: i.episode_id == ^episode.id,
        order_by: [desc: i.captured_at, desc: i.id],
        limit: 1
    ) ||
      %{counts: episode.counts, captured_at: episode.started_at}
  end

  def get_image(id) when is_binary(id) do
    case String.split(id, "-") do
      [episode_id] ->
        initial_image(get_episode(episode_id))

      [episode_id, image_id] ->
        with %Episode{} = episode <- get_episode(episode_id),
             {number, ""} when number > 0 and number <= 9_223_372_036_854_775_807 <-
               Integer.parse(image_id),
             %Image{} = image <- Repo.get_by(Image, id: number, episode_id: episode.id) do
          Map.merge(
            Map.from_struct(episode),
            Map.take(
              Map.from_struct(image),
              [
                :snapshot_key,
                :width,
                :height,
                :byte_size,
                :quality,
                :engine,
                :generation,
                :counts,
                :captured_at
              ]
            )
          )
          |> Map.merge(%{id: id, episode_id: episode.id})
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  def get_image(id) when is_integer(id), do: initial_image(get_episode(id))
  def get_image(_), do: nil
  defp initial_image(nil), do: nil

  defp initial_image(e),
    do: e |> Map.from_struct() |> Map.merge(%{episode_id: e.id, captured_at: e.started_at})

  def list_images(filters \\ %{}, page \\ 1) do
    page = normalize_page(page)

    image_query(filters)
    |> order_by([i], desc: i.captured_at, desc: i.id)
    |> limit(24)
    |> offset(^((page - 1) * 24))
    |> Repo.all()
  end

  def count_images(filters \\ %{}), do: filters |> image_query() |> Repo.aggregate(:count)

  defp normalize_page(page) when is_integer(page), do: max(1, min(page, 10_000))
  defp normalize_page(_page), do: 1

  defp observation_time(at, last_seen),
    do: observation_time(DateTime.compare(at, last_seen), at, last_seen)

  defp observation_time(:lt, _at, last_seen), do: last_seen
  defp observation_time(_order, at, _last_seen), do: at

  defp image_query(filters) do
    initial =
      from e in Episode,
        select: %{
          id: fragment("?::text", e.id),
          episode_id: e.id,
          captured_at: e.started_at,
          camera_id: e.camera_id,
          zone_id: e.zone_id,
          zone_name: e.zone_name,
          zone_revision: e.zone_revision,
          started_at: e.started_at,
          last_seen_at: e.last_seen_at,
          ended_at: e.ended_at,
          snapshot_key: e.snapshot_key,
          width: e.width,
          height: e.height,
          byte_size: e.byte_size,
          quality: e.quality,
          engine: e.engine,
          generation: e.generation,
          counts: e.counts
        }

    additional =
      from i in Image,
        join: e in Episode,
        on: e.id == i.episode_id,
        select: %{
          id: fragment("?::text || '-' || ?::text", e.id, i.id),
          episode_id: e.id,
          captured_at: i.captured_at,
          camera_id: e.camera_id,
          zone_id: e.zone_id,
          zone_name: e.zone_name,
          zone_revision: e.zone_revision,
          started_at: e.started_at,
          last_seen_at: e.last_seen_at,
          ended_at: e.ended_at,
          snapshot_key: i.snapshot_key,
          width: i.width,
          height: i.height,
          byte_size: i.byte_size,
          quality: i.quality,
          engine: i.engine,
          generation: i.generation,
          counts: i.counts
        }

    combined = union_all(initial, ^additional)

    Enum.reduce(filters, from(i in subquery(combined)), fn
      {"camera_id", id}, q when is_binary(id) and id != "" -> where(q, [i], i.camera_id == ^id)
      {"zone_id", id}, q when is_binary(id) and id != "" -> where(q, [i], i.zone_id == ^id)
      {"from", %DateTime{} = at}, q -> where(q, [i], i.captured_at >= ^at)
      {"until", %DateTime{} = at}, q -> where(q, [i], i.captured_at < ^at)
      _, q -> q
    end)
    |> Sentinel.OperationalReports.History.restrict(filters, :captured_at, :zone_revision)
  end

  def historical_options do
    cameras =
      Repo.all(from e in Episode, distinct: true, select: e.camera_id, order_by: e.camera_id)

    zones =
      Repo.all(
        from e in Episode, distinct: true, select: {e.zone_name, e.zone_id}, order_by: e.zone_name
      )

    %{cameras: cameras, zones: zones}
  end

  defp query(filters) do
    Enum.reduce(filters, Episode, fn
      {"camera_id", id}, q when is_binary(id) and id != "" -> where(q, [e], e.camera_id == ^id)
      {"zone_id", id}, q when is_binary(id) and id != "" -> where(q, [e], e.zone_id == ^id)
      {"from", %DateTime{} = at}, q -> where(q, [e], e.started_at >= ^at)
      {"until", %DateTime{} = at}, q -> where(q, [e], e.started_at < ^at)
      _, q -> q
    end)
    |> Sentinel.OperationalReports.History.restrict(filters, :started_at, :zone_revision)
  end
end
