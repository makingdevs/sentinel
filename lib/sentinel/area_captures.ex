defmodule Sentinel.AreaCaptures do
  @moduledoc "Private, indefinitely retained area episodes, independent of crossing retention."
  import Ecto.Query
  alias Sentinel.Repo
  alias Sentinel.AreaCaptures.Episode

  def config(key, default),
    do: Application.get_env(:sentinel, :area_captures, []) |> Keyword.get(key, default)

  def catalog_details(camera_ids) do
    sets =
      Repo.all(from s in Sentinel.DetectionZones.ZoneSet, where: s.camera_id in ^camera_ids)
      |> Map.new(&{&1.camera_id, &1})

    captures =
      Repo.all(
        from e in Episode,
          where: e.camera_id in ^camera_ids,
          group_by: e.camera_id,
          select: {e.camera_id, max(e.started_at)}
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
    at = if DateTime.compare(at, episode.last_seen_at) == :lt, do: episode.last_seen_at, else: at
    episode |> Episode.changeset(%{last_seen_at: at}) |> Repo.update()
  end

  def close(episode, at) do
    at = if DateTime.compare(at, episode.last_seen_at) == :lt, do: episode.last_seen_at, else: at
    episode |> Episode.changeset(%{ended_at: at}) |> Repo.update()
  end

  def list_episodes(filters \\ %{}, page \\ 1) do
    page = if is_integer(page), do: max(1, min(page, 10_000)), else: 1

    filters
    |> query()
    |> order_by([e], desc: e.started_at, desc: e.id)
    |> limit(24)
    |> offset(^((page - 1) * 24))
    |> Repo.all()
  end

  def count_episodes(filters \\ %{}), do: filters |> query() |> Repo.aggregate(:count)

  def stats do
    Repo.one(
      from e in Episode,
        select: %{
          episodes: count(e.id),
          bytes: coalesce(sum(e.byte_size), 0),
          open: filter(count(e.id), is_nil(e.ended_at))
        }
    )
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
  end
end
