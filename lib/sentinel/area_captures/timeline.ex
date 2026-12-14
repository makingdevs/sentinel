defmodule Sentinel.AreaCaptures.Timeline do
  @moduledoc "Bounded activity histogram of saved images, aggregated in PostgreSQL before pagination."
  alias Sentinel.Repo

  @operational_sql Sentinel.OperationalReports.History.sql(
                     "images.captured_at",
                     "images.zone_revision",
                     6
                   )
  @max_bins 288
  @steps [300, 900, 3600, 21_600, 86_400, 604_800, 2_592_000, 31_536_000]

  def activity(query) do
    with {:ok, range} <- range(query),
         true <- valid_id?(query["camera_id"]) and valid_id?(query["zone_id"]),
         {:ok, result} <-
           Repo.query(
             """
             SELECT floor(extract(epoch FROM (captured_at - $1::timestamp)) / $3::bigint)::integer AS bin,
                    camera_id, count(*)
             FROM (
               SELECT started_at AS captured_at, camera_id, zone_id, zone_revision FROM area_capture_episodes
               UNION ALL
               SELECT i.captured_at, e.camera_id, e.zone_id, e.zone_revision
               FROM area_capture_images i JOIN area_capture_episodes e ON e.id = i.episode_id
             ) images
             WHERE captured_at >= $1 AND captured_at < $2
               AND ($4::text IS NULL OR camera_id = $4)
               AND ($5::text IS NULL OR zone_id = $5)
               AND #{@operational_sql}
             GROUP BY bin, camera_id ORDER BY bin, camera_id
             """,
             [
               DateTime.to_naive(range.from),
               DateTime.to_naive(range.until),
               range.step,
               blank(query["camera_id"]),
               blank(query["zone_id"])
             ] ++ Sentinel.OperationalReports.History.sql_params(query)
           ) do
      grouped = Enum.group_by(result.rows, fn [bin, _, _] -> bin end)

      bins =
        for id <- 0..(range.count - 1) do
          cameras =
            Enum.map(Map.get(grouped, id, []), fn [_, camera, count] ->
              %{camera_id: camera, count: count}
            end)

          Map.merge(bin_bounds(range, id), %{
            cameras: cameras,
            count: Enum.sum(Enum.map(cameras, & &1.count))
          })
        end

      legend =
        result.rows
        |> Enum.reduce(%{}, fn [_, camera, count], acc ->
          Map.update(acc, camera, count, &(&1 + count))
        end)
        |> Enum.sort()

      {:ok,
       Map.merge(range, %{
         bins: bins,
         legend: legend,
         total: Enum.sum(Enum.map(bins, & &1.count)),
         peak: Enum.reduce(bins, 1, &max(&1.count, &2))
       })}
    else
      false -> {:error, :invalid_filters}
      error -> error
    end
  end

  def selection(_query, value) when value in [nil, ""], do: {:ok, nil}

  def selection(query, value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} -> selection(query, id)
      _ -> {:error, :invalid_selection}
    end
  end

  def selection(query, id) when is_integer(id) do
    with {:ok, range} <- range(query), true <- id >= 0 and id < range.count do
      {:ok, bin_bounds(range, id)}
    else
      _ -> {:error, :invalid_selection}
    end
  end

  def selection(_, _), do: {:error, :invalid_selection}

  def range(%{"from" => %DateTime{} = from, "until" => %DateTime{} = until}) do
    seconds = DateTime.diff(until, from)

    if seconds > 0 do
      step =
        Enum.find(@steps, &(ceil_div(seconds, &1) <= @max_bins)) || ceil_div(seconds, @max_bins)

      {:ok, %{from: from, until: until, step: step, count: ceil_div(seconds, step)}}
    else
      {:error, :invalid_range}
    end
  end

  def range(_), do: {:error, :invalid_range}

  defp bin_bounds(range, id) do
    from = DateTime.add(range.from, id * range.step)

    until =
      DateTime.add(range.from, min((id + 1) * range.step, DateTime.diff(range.until, range.from)))

    %{id: id, from: from, until: until}
  end

  defp valid_id?(id), do: is_nil(id) or is_binary(id)
  defp blank(""), do: nil
  defp blank(id), do: id
  defp ceil_div(n, d), do: div(n + d - 1, d)
end
