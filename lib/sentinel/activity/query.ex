defmodule Sentinel.Activity.Query do
  @moduledoc false
  def sql do
    """
    WITH crossings AS MATERIALIZED (
      SELECT id, camera_id, direction, crossed_at,
             COALESCE(snapshot_received_at, crossed_at) AS captured_at
      FROM passage_events
      WHERE crossed_at >= $1 AND crossed_at < $2 AND ($3 = '' OR camera_id = $3)
    ), episodes AS MATERIALIZED (
      SELECT id, camera_id FROM area_capture_episodes
      WHERE started_at >= $1 AND started_at < $2 AND ($3 = '' OR camera_id = $3)
    ), photos AS MATERIALIZED (
      SELECT e.id AS episode_id, 0::bigint AS image_id, e.camera_id, e.zone_name,
             e.started_at AS captured_at, e.counts, 'initial' AS origin
      FROM area_capture_episodes e
      WHERE e.started_at >= $1 AND e.started_at < $2 AND ($3 = '' OR e.camera_id = $3)
      UNION ALL
      SELECT e.id, i.id, e.camera_id, e.zone_name, i.captured_at, i.counts, 'additional'
      FROM area_capture_images i JOIN area_capture_episodes e ON e.id = i.episode_id
      WHERE i.captured_at >= $1 AND i.captured_at < $2 AND ($3 = '' OR e.camera_id = $3)
    ), cross_cameras AS (
      SELECT camera_id, count(*) AS crossings,
             count(*) FILTER (WHERE direction = 'entry') AS entries,
             count(*) FILTER (WHERE direction = 'exit') AS exits,
             max(crossed_at) AS last_at FROM crossings GROUP BY camera_id
    ), episode_cameras AS (
      SELECT camera_id, count(*) AS episodes FROM episodes GROUP BY camera_id
    ), photo_cameras AS (
      SELECT camera_id, count(*) AS captures, max(captured_at) AS last_at
      FROM photos GROUP BY camera_id
    ), camera_ids AS (
      SELECT camera_id FROM cross_cameras UNION SELECT camera_id FROM photo_cameras
    ), camera_rows AS (
      SELECT ids.camera_id AS id, COALESCE(c.branch, '') AS branch,
             COALESCE(c.label, ids.camera_id) AS label, COALESCE(c.color, 'slate') AS color,
             COALESCE(x.entries,0) AS entries, COALESCE(x.exits,0) AS exits,
             COALESCE(x.crossings,0) AS crossings, COALESCE(e.episodes,0) AS episodes,
             COALESCE(p.captures,0) AS captures, GREATEST(x.last_at,p.last_at) AS last_at
      FROM camera_ids ids LEFT JOIN cameras c ON c.id = ids.camera_id
      LEFT JOIN cross_cameras x USING(camera_id)
      LEFT JOIN episode_cameras e USING(camera_id)
      LEFT JOIN photo_cameras p USING(camera_id)
    ), cross_hours AS (
      SELECT extract(hour FROM crossed_at - interval '6 hours')::int AS hour,
             count(*) FILTER (WHERE direction = 'entry') AS entries,
             count(*) FILTER (WHERE direction = 'exit') AS exits
      FROM crossings GROUP BY 1
    ), photo_hours AS (
      SELECT extract(hour FROM captured_at - interval '6 hours')::int AS hour,
             count(*) FILTER (WHERE origin = 'initial') AS initial,
             count(*) FILTER (WHERE origin = 'additional') AS additional
      FROM photos GROUP BY 1
    ), bins AS (
      SELECT h AS hour, ($1 + h * interval '1 hour' < $2) AS observed,
             COALESCE(x.entries,0) AS entries, COALESCE(x.exits,0) AS exits,
             COALESCE(p.initial,0) AS initial, COALESCE(p.additional,0) AS additional
      FROM generate_series(0,23) h LEFT JOIN cross_hours x ON x.hour = h
      LEFT JOIN photo_hours p ON p.hour = h
    ), crossing_sample_rows AS (
      SELECT * FROM crossings ORDER BY captured_at DESC, id DESC LIMIT 6
    ), crossing_samples AS (
      SELECT 'crossing-' || x.id AS id, x.id AS event_id, x.camera_id,
             COALESCE(c.label,x.camera_id) AS label, x.direction, x.crossed_at,
             x.captured_at, x.captured_at > x.crossed_at AS late
      FROM crossing_sample_rows x LEFT JOIN cameras c ON c.id = x.camera_id
    ), area_sample_rows AS (
      SELECT * FROM photos ORDER BY captured_at DESC, episode_id DESC, image_id DESC LIMIT 6
    ), area_samples AS (
      SELECT 'area-' || p.episode_id || '-' || p.image_id AS id,
             p.episode_id, p.image_id, p.camera_id, COALESCE(c.label,p.camera_id) AS label,
             p.zone_name, p.captured_at, p.counts, p.origin
      FROM area_sample_rows p LEFT JOIN cameras c ON c.id = p.camera_id
    )
    SELECT jsonb_build_object(
      'camera_known', (SELECT EXISTS(SELECT 1 FROM cameras WHERE id = $3)),
      'totals', jsonb_build_object(
        'entries', (SELECT count(*) FROM crossings WHERE direction='entry'),
        'exits', (SELECT count(*) FROM crossings WHERE direction='exit'),
        'crossings', (SELECT count(*) FROM crossings),
        'episodes', (SELECT count(*) FROM episodes),
        'captures', (SELECT count(*) FROM photos),
        'cameras', (SELECT count(*) FROM camera_ids)),
      'bins', (SELECT jsonb_agg(to_jsonb(b) ORDER BY hour) FROM bins b),
      'peak_hour', (SELECT hour FROM bins WHERE entries + exits > 0 ORDER BY entries + exits DESC, hour LIMIT 1),
      'camera_total', (SELECT count(*) FROM camera_ids),
      'cameras', COALESCE((SELECT jsonb_agg(to_jsonb(r) ORDER BY branch,label,id) FROM
        (SELECT * FROM camera_rows ORDER BY branch,label,id LIMIT 20 OFFSET $4) r),'[]'::jsonb),
      'crossing_samples', COALESCE((SELECT jsonb_agg(to_jsonb(s) ORDER BY captured_at DESC, event_id DESC) FROM crossing_samples s),'[]'::jsonb),
      'area_samples', COALESCE((SELECT jsonb_agg(to_jsonb(s) ORDER BY captured_at DESC, episode_id DESC, image_id DESC) FROM area_samples s),'[]'::jsonb))
    """
  end
end
