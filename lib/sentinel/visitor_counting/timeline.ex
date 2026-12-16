defmodule Sentinel.VisitorCounting.Timeline do
  @moduledoc "Bounded Mexico City image activity queries. All grouping happens in PostgreSQL."
  alias Sentinel.Repo

  @page_size 24
  @restriction Sentinel.OperationalReports.History.sql(
                 "images.image_at",
                 "images.rule_revision",
                 6
               )
  @filtered """
  SELECT id, camera_id, direction, COALESCE(snapshot_received_at, crossed_at) AS image_at
  FROM (SELECT *, COALESCE(snapshot_received_at, crossed_at) AS image_at FROM passage_events) images
  WHERE COALESCE(snapshot_received_at, crossed_at) >= $1
    AND COALESCE(snapshot_received_at, crossed_at) < $2
    AND ($3::text IS NULL OR camera_id = $3)
    AND ($4::text IS NULL OR direction = $4)
    AND ($5::text[] IS NULL OR camera_id = ANY($5))
    AND #{@restriction}
  """
  @groups """
  WITH filtered AS (
  #{@filtered}
  ), previous AS (
    SELECT *, lag(image_at) OVER (PARTITION BY camera_id ORDER BY image_at, id) AS previous_at
    FROM filtered
  ), numbered AS (
    SELECT *, sum(CASE WHEN previous_at IS NULL OR image_at - previous_at > interval '120 seconds'
                       THEN 1 ELSE 0 END)
      OVER (PARTITION BY camera_id ORDER BY image_at, id ROWS UNBOUNDED PRECEDING) AS group_number
    FROM previous
  ), groups AS (
    SELECT camera_id, group_number, min(image_at) AS started_at, max(image_at) AS ended_at,
           count(*) AS image_count, min(id) AS anchor_id
    FROM numbered GROUP BY camera_id, group_number
  )
  """

  def bounds(%Date{} = date) do
    {:ok,
     {Sentinel.LocalTime.midnight_utc(date), Sentinel.LocalTime.midnight_utc(Date.add(date, 1))}}
  end

  def bounds(day) when is_binary(day) do
    case Date.from_iso8601(day) do
      {:ok, date} -> bounds(date)
      _ -> {:error, :invalid_day}
    end
  end

  def bounds(_), do: {:error, :invalid_day}

  def activity(day, filters \\ %{}, page \\ 1) do
    with {:ok, params} <- params(day, filters),
         {:ok, density} <-
           Repo.query(
             """
             WITH filtered AS (#{@filtered})
             SELECT floor(extract(epoch FROM (image_at - $1)) / 300)::integer AS bin, camera_id, count(*)
             FROM filtered GROUP BY bin, camera_id ORDER BY bin, camera_id
             """,
             List.replace_at(params, 2, nil)
           ),
         {:ok, result} <-
           Repo.query(
             @groups <>
               """
               SELECT camera_id, started_at, ended_at, image_count, anchor_id, count(*) OVER ()
               FROM groups ORDER BY started_at, camera_id, anchor_id LIMIT 24 OFFSET $13
               """,
             params ++ [offset(page)]
           ),
         {:ok, totals} <-
           Repo.query(
             @groups <> "SELECT count(*), COALESCE(sum(image_count), 0)::bigint FROM groups",
             params
           ) do
      camera_ids = density.rows |> Enum.map(fn [_, id, _] -> id end) |> Enum.uniq()
      selected_camera = Enum.at(params, 2)

      rows =
        Enum.filter(density.rows, fn [_, id, _] ->
          is_nil(selected_camera) or id == selected_camera
        end)

      camera_counts = Enum.group_by(rows, fn [bin, _camera, _count] -> bin end)

      counts =
        Enum.reduce(rows, %{}, fn [bin, _camera, count], acc ->
          Map.update(acc, bin, count, &(&1 + count))
        end)

      [[group_count, image_count]] = totals.rows

      groups =
        Enum.map(result.rows, fn [camera, start_at, end_at, count, anchor, _] ->
          %{
            id: anchor,
            camera_id: camera,
            started_at: utc(start_at),
            ended_at: utc(end_at),
            image_count: count
          }
        end)

      {:ok,
       %{
         bins:
           for bin <- 0..287 do
             cameras =
               Enum.map(Map.get(camera_counts, bin, []), fn [_bin, camera_id, count] ->
                 %{camera_id: camera_id, count: count}
               end)

             %{id: bin, count: Map.get(counts, bin, 0), cameras: cameras}
           end,
         camera_ids: camera_ids,
         groups: groups,
         group_count: group_count,
         image_count: image_count,
         page: page_number(page),
         page_size: @page_size
       }}
    end
  end

  def group(day, filters, id)
      when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 do
    with {:ok, params} <- params(day, filters),
         {:ok, result} <-
           Repo.query(
             @groups <> "SELECT camera_id, started_at, ended_at FROM groups WHERE anchor_id = $13",
             params ++ [id]
           ) do
      case result.rows do
        [[camera, start_at, end_at]] ->
          {:ok, %{camera_id: camera, started_at: utc(start_at), ended_at: utc(end_at)}}

        [] ->
          {:error, :invalid_selection}
      end
    end
  end

  def group(_, _, _), do: {:error, :invalid_selection}

  def totals(day, filters) do
    with {:ok, params} <- params(day, filters),
         {:ok, result} <-
           Repo.query(
             "WITH filtered AS (#{@filtered}) SELECT direction, count(*) FROM filtered GROUP BY direction",
             params
           ) do
      counts = Map.new(result.rows, fn [direction, count] -> {direction, count} end)
      {:ok, %{entry: Map.get(counts, "entry", 0), exit: Map.get(counts, "exit", 0)}}
    end
  end

  def images(day, filters \\ %{}, selection \\ nil, page \\ 1) do
    query_images(day, filters, selection, page, @page_size)
  end

  def images_page(day, filters, selection, page) do
    with {:ok, images} <- query_images(day, filters, selection, page, @page_size + 1) do
      {events, rest} = Enum.split(images, @page_size)
      {:ok, events, rest != []}
    end
  end

  defp query_images(day, filters, selection, page, limit) do
    with {:ok, params} <- params(day, filters),
         {:ok, predicate, selection_params} <- selection(selection),
         {:ok, result} <-
           Repo.query(
             @groups <>
               """
               , page AS (
                 SELECT n.id, n.image_at FROM numbered n JOIN groups g
                   ON n.camera_id = g.camera_id AND n.group_number = g.group_number
                 WHERE #{predicate}
                 ORDER BY n.image_at DESC, n.id DESC LIMIT $#{13 + length(selection_params)} OFFSET $#{14 + length(selection_params)}
               )
               SELECT e.* FROM page JOIN passage_events e ON e.id = page.id
               ORDER BY page.image_at DESC, page.id DESC
               """,
             params ++ selection_params ++ [limit, offset(page)]
           ) do
      events =
        Enum.map(
          result.rows,
          &Repo.load(Sentinel.VisitorCounting.PassageEvent, {result.columns, &1})
        )

      {:ok, events}
    end
  end

  defp selection({:group, id, %DateTime{} = start_at, %DateTime{} = end_at})
       when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 do
    if DateTime.compare(start_at, end_at) != :gt,
      do:
        {:ok, "g.anchor_id = $13 AND n.image_at >= $14 AND n.image_at <= $15",
         [id, DateTime.to_naive(start_at), DateTime.to_naive(end_at)]},
      else: {:error, :invalid_selection}
  end

  defp selection(nil), do: {:ok, "true", []}

  defp selection({:group, id}) when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807,
    do: {:ok, "g.anchor_id = $13", [id]}

  defp selection({:bin, bin}) when is_integer(bin) and bin in 0..287,
    do: {:ok, "floor(extract(epoch FROM (n.image_at - $1)) / 300)::integer = $13", [bin]}

  defp selection(_), do: {:error, :invalid_selection}

  defp params(day, filters) when is_map(filters) do
    with {:ok, {start_at, end_at}} <- bounds(day) do
      camera = Map.get(filters, "camera_id")
      direction = Map.get(filters, "direction")
      camera_ids = Map.get(filters, "camera_ids")

      if (is_nil(camera) or is_binary(camera)) and direction in [nil, "", "entry", "exit"] and
           (is_nil(camera_ids) or (is_list(camera_ids) and Enum.all?(camera_ids, &is_binary/1))) do
        {:ok,
         [
           DateTime.to_naive(start_at),
           DateTime.to_naive(end_at),
           blank(camera),
           blank(direction),
           camera_ids
         ] ++ Sentinel.OperationalReports.History.sql_params(filters)}
      else
        {:error, :invalid_filters}
      end
    end
  end

  defp params(_, _), do: {:error, :invalid_filters}
  defp blank(""), do: nil
  defp blank(value), do: value
  defp page_number(page) when is_integer(page), do: max(1, min(page, 10_000))
  defp page_number(_), do: 1
  defp offset(page), do: (page_number(page) - 1) * @page_size
  defp utc(%NaiveDateTime{} = value), do: DateTime.from_naive!(value, "Etc/UTC")
  defp utc(value), do: value
end
