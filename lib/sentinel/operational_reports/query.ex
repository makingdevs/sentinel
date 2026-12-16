defmodule Sentinel.OperationalReports.Query do
  @moduledoc false
  def sql do
    """
    WITH periods AS (
      SELECT 'current'::text period, $1::timestamp start_at, $2::timestamp end_at
      UNION ALL SELECT 'base', $3::timestamp, $4::timestamp
    ), calendar(period,start_at,end_at,local_day) AS MATERIALIZED (
      SELECT p.period,p.start_at,p.end_at,
        date_trunc('day',p.start_at-interval '6 hours') + n*interval '1 day'
      FROM periods p CROSS JOIN generate_series(0,92) d(n)
      WHERE date_trunc('day',p.start_at-interval '6 hours') + n*interval '1 day'
        <= date_trunc('day',p.end_at-interval '6 hours')
    ), slots AS MATERIALIZED (
      SELECT p.period, p.local_day::date AS local_day, h.hour AS local_hour,
        greatest(p.local_day+(h.hour+6)*interval '1 hour',p.start_at) AS start_at,
        least(p.local_day+(h.hour+7)*interval '1 hour',p.end_at) AS end_at
      FROM calendar p CROSS JOIN generate_series(0,23) h(hour)
    ), first_sources AS (
      SELECT DISTINCT ON (camera_id) * FROM operational_sources ORDER BY camera_id, "from", id
    ), revisions AS (
      SELECT s.*, s."from" effective_from, coalesce(s.until, 'infinity'::timestamp) effective_until,
        true certified FROM operational_sources s
      UNION ALL
      SELECT s.*, '-infinity'::timestamp, s."from", false FROM first_sources s
    ), windows AS (
      SELECT p.period,s.id source_id,s.camera_id,s.branch_id,s.label,s.certified,
        s.rule_revision,s.zone_revision,s.opening_hour,s.closing_hour,p.local_day,p.local_hour,
        greatest(p.start_at,s.effective_from) AS start_at,
        least(p.end_at,s.effective_until) AS end_at
      FROM slots p JOIN revisions s ON s.effective_from<p.end_at AND s.effective_until>p.start_at
      WHERE p.local_hour>=s.opening_hour AND p.local_hour<s.closing_hour
        AND ($5::text='' OR s.branch_id::text=$5) AND ($6::text='' OR s.camera_id=$6)
    ), valid_windows AS (
      SELECT *, row_number() OVER () wid FROM windows WHERE start_at < end_at
    ), raw_facts AS (
      SELECT e.camera_id, e.rule_revision, e.crossed_at
      FROM passage_events e
      WHERE e.crossed_at >= $3 AND e.crossed_at < $2
        AND NOT EXISTS (SELECT 1 FROM operational_crossing_facts a WHERE a.dedupe_key=e.dedupe_key)
    ), raw_counts AS (
      SELECT w.wid,count(*) crossings FROM valid_windows w JOIN raw_facts f
        ON f.camera_id=w.camera_id AND date_trunc('hour',f.crossed_at)=date_trunc('hour',w.start_at)
        AND f.crossed_at>=w.start_at AND f.crossed_at<w.end_at
        AND (NOT w.certified OR f.rule_revision=w.rule_revision)
      GROUP BY w.wid
    ), archived_counts AS (
      SELECT w.wid,sum(h.count) crossings FROM valid_windows w JOIN operational_hourly_crossings h
        ON h.camera_id=w.camera_id AND h.hour=w.start_at
        AND (NOT w.certified OR h.rule_revision=w.rule_revision)
      WHERE w.start_at=date_trunc('hour',w.start_at) AND w.end_at=w.start_at+interval '1 hour'
      GROUP BY w.wid
      UNION ALL
      SELECT w.wid,count(*) FROM valid_windows w JOIN operational_crossing_facts f
        ON f.camera_id=w.camera_id AND date_trunc('hour',f.crossed_at)=date_trunc('hour',w.start_at)
        AND f.crossed_at>=w.start_at AND f.crossed_at<w.end_at
        AND (NOT w.certified OR f.rule_revision=w.rule_revision)
      WHERE NOT (w.start_at=date_trunc('hour',w.start_at) AND w.end_at=w.start_at+interval '1 hour')
      GROUP BY w.wid
    ), coverage_hours AS MATERIALIZED (
      SELECT c.*,h.hour FROM operational_coverage c
      CROSS JOIN LATERAL generate_series(
        date_trunc('hour',greatest(c."from",$3)),
        date_trunc('hour',least(c.until,$2)-interval '1 microsecond'),
        interval '1 hour') h(hour)
      WHERE c."from"<$2 AND c.until>$3
    ), gap_hours AS MATERIALIZED (
      SELECT g.*,h.hour FROM operational_observation_gaps g
      CROSS JOIN LATERAL generate_series(
        date_trunc('hour',greatest(g."from",$3)),
        date_trunc('hour',least(g.until,$2)-interval '1 microsecond'),
        interval '1 hour') h(hour)
      WHERE g."from"<$2 AND g.until>$3
    ), covered AS (
      SELECT w.wid,c.kind,
        sum(extract(epoch FROM least(c.until,w.end_at)-greatest(c."from",w.start_at))) seconds
      FROM valid_windows w JOIN coverage_hours c ON c.source_id=w.source_id
        AND c.hour=date_trunc('hour',w.start_at)
        AND c."from"<w.end_at AND c.until>w.start_at AND w.certified
      GROUP BY w.wid,c.kind
    ), lost AS (
      SELECT w.wid,c.kind,
        sum(extract(epoch FROM least(g.until,c.until,w.end_at)-greatest(g."from",c."from",w.start_at))) seconds
      FROM valid_windows w JOIN coverage_hours c ON c.source_id=w.source_id
        AND c.hour=date_trunc('hour',w.start_at)
        AND c."from"<w.end_at AND c.until>w.start_at AND w.certified
      JOIN gap_hours g ON g.camera_id=w.camera_id AND g.kind=c.kind AND g.hour=c.hour
        AND g."from"<least(c.until,w.end_at) AND g.until>greatest(c."from",w.start_at)
      GROUP BY w.wid,c.kind
    ), crossing_bins AS (
      SELECT w.period,w.source_id,w.camera_id,w.branch_id,w.label,w.certified,
        w.local_day,w.local_hour,w.start_at,w.end_at,w.rule_revision,w.opening_hour,w.closing_hour,
        extract(epoch FROM w.end_at-w.start_at) expected_seconds,
        coalesce(r.crossings,0)+coalesce(a.crossings,0) crossings,
        coalesce(c.seconds,0)-coalesce(l.seconds,0) covered_seconds
      FROM valid_windows w
      LEFT JOIN raw_counts r USING(wid) LEFT JOIN archived_counts a USING(wid)
      LEFT JOIN covered c ON c.wid=w.wid AND c.kind='crossings'
      LEFT JOIN lost l ON l.wid=w.wid AND l.kind='crossings'
      WHERE w.rule_revision>0
    ), transport_bins AS (
      SELECT period,camera_id,branch_id,certified,local_day,local_hour,rule_revision,
        opening_hour,closing_hour,crossings,expected_seconds,covered_seconds
      FROM crossing_bins WHERE period='current'
      UNION ALL
      SELECT period,camera_id,branch_id,bool_and(certified),NULL::date,NULL::int,rule_revision,
        opening_hour,closing_hour,sum(crossings),sum(expected_seconds),sum(covered_seconds)
      FROM crossing_bins WHERE period='base'
      GROUP BY period,camera_id,branch_id,rule_revision,opening_hour,closing_hour
    ), area_coverage AS (
      SELECT w.period,w.camera_id,w.branch_id,w.zone_revision,
        sum(extract(epoch FROM w.end_at-w.start_at)) expected_seconds,
        sum(coalesce(c.seconds,0)-coalesce(l.seconds,0)) covered_seconds
      FROM valid_windows w LEFT JOIN covered c ON c.wid=w.wid AND c.kind='areas'
      LEFT JOIN lost l ON l.wid=w.wid AND l.kind='areas'
      WHERE w.zone_revision>0 GROUP BY w.period,w.camera_id,w.branch_id,w.zone_revision
    ), selected_episodes AS MATERIALIZED (
      SELECT id,camera_id,zone_id,zone_name,zone_revision,started_at,last_seen_at,ended_at
      FROM area_capture_episodes WHERE started_at<$2
    ), episode_hours AS MATERIALIZED (
      SELECT e.*,h.hour FROM selected_episodes e
      CROSS JOIN LATERAL generate_series(date_trunc('hour',greatest(e.started_at,$3)),
        date_trunc('hour',least(coalesce(e.ended_at,e.last_seen_at),$2)),interval '1 hour') h(hour)
      WHERE coalesce(e.ended_at,e.last_seen_at)>=$3
    ), area_episodes AS (
      SELECT DISTINCT w.period, w.camera_id, w.branch_id, e.zone_id, e.zone_name, e.zone_revision
      FROM valid_windows w JOIN episode_hours e ON e.camera_id=w.camera_id
        AND e.hour=date_trunc('hour',w.start_at)
        AND e.started_at < w.end_at AND coalesce(e.ended_at,e.last_seen_at+interval '1 microsecond') > w.start_at
        AND (NOT w.certified OR e.zone_revision=w.zone_revision)
      WHERE ($7::text='' OR e.zone_id=$7)
    ), photos AS (
      SELECT e.camera_id,e.zone_id,e.zone_name,e.zone_revision,e.started_at captured_at,e.id::text image_id, 'initial'::text origin FROM selected_episodes e WHERE e.started_at >= $3 AND e.started_at < $2
      UNION ALL
      SELECT e.camera_id,e.zone_id,e.zone_name,e.zone_revision,i.captured_at,
        e.id::text||'-'||i.id::text, 'additional'
      FROM area_capture_images i JOIN selected_episodes e ON e.id=i.episode_id
      WHERE i.captured_at >= $3 AND i.captured_at < $2
    ), area_photos AS (
      SELECT w.period,w.camera_id,w.branch_id,p.zone_id,p.zone_revision,
        (array_agg(p.image_id ORDER BY p.captured_at DESC,p.image_id DESC))[1] image_id
      FROM valid_windows w JOIN photos p ON p.camera_id=w.camera_id AND date_trunc('hour',p.captured_at)=date_trunc('hour',w.start_at)
        AND p.captured_at >= w.start_at AND p.captured_at < w.end_at
        AND (NOT w.certified OR p.zone_revision=w.zone_revision)
      WHERE ($7::text='' OR p.zone_id=$7)
      GROUP BY w.period,w.camera_id,w.branch_id,p.zone_id,p.zone_revision
    ), density_window AS (
      SELECT $1::timestamp start_at, $2::timestamp end_at,
        greatest(300,ceil(extract(epoch FROM ($2::timestamp-$1::timestamp))/288.0))::bigint step
    ), photo_observations AS MATERIALIZED (
      SELECT p.*, w.local_hour,w.local_day,w.branch_id FROM photos p JOIN valid_windows w
        ON w.period='current' AND w.camera_id=p.camera_id
        AND date_trunc('hour',p.captured_at)=date_trunc('hour',w.start_at)
        AND p.captured_at>=w.start_at AND p.captured_at<w.end_at
        AND (NOT w.certified OR p.zone_revision=w.zone_revision)
      WHERE ($7::text='' OR p.zone_id=$7)
    ), image_observations AS MATERIALIZED (
      SELECT e.camera_id, coalesce(e.snapshot_received_at,e.crossed_at) captured_at
      FROM passage_events e JOIN valid_windows w
        ON w.period='current' AND w.camera_id=e.camera_id
        AND date_trunc('hour',coalesce(e.snapshot_received_at,e.crossed_at))=date_trunc('hour',w.start_at)
        AND coalesce(e.snapshot_received_at,e.crossed_at)>=w.start_at
        AND coalesce(e.snapshot_received_at,e.crossed_at)<w.end_at
        AND (NOT w.certified OR e.rule_revision=w.rule_revision)
      WHERE w.rule_revision>0
    ), density_observations AS (
      SELECT 'crossings' kind,camera_id,captured_at FROM image_observations
      UNION ALL SELECT 'areas',camera_id,captured_at FROM photo_observations
    ), density_counts AS (
      SELECT o.kind, floor(extract(epoch FROM (o.captured_at-d.start_at))/d.step)::int bin,
        o.camera_id, count(*) total
      FROM density_observations o CROSS JOIN density_window d GROUP BY 1,2,3
    ), density_bins AS (
      SELECT k.kind,n.bin,d.start_at+n.bin*d.step*interval '1 second' from_at,
        least(d.end_at,d.start_at+(n.bin+1)*d.step*interval '1 second') until_at,
        coalesce(sum(c.total),0)::bigint count,
        coalesce(jsonb_agg(jsonb_build_object('camera_id',c.camera_id,'count',c.total)
          ORDER BY c.camera_id) FILTER (WHERE c.camera_id IS NOT NULL),'[]'::jsonb) cameras
      FROM density_window d CROSS JOIN (VALUES ('crossings'),('areas')) k(kind)
      CROSS JOIN LATERAL generate_series(0,least(287,ceil(extract(epoch FROM (d.end_at-d.start_at))/d.step)::int-1)) n(bin)
      LEFT JOIN density_counts c ON c.kind=k.kind AND c.bin=n.bin
      GROUP BY k.kind,n.bin,d.start_at,d.end_at,d.step
    ), hourly_photos AS (
      SELECT local_hour, count(*) FILTER (WHERE origin='initial') initial,
        count(*) FILTER (WHERE origin='additional') additional FROM photo_observations GROUP BY 1
    ), area_rhythm AS (
      SELECT camera_id,branch_id,zone_id,zone_name,zone_revision,local_day,local_hour,
        count(*) photos,count(*) FILTER (WHERE origin='initial') initial,
        count(*) FILTER (WHERE origin='additional') additional
      FROM photo_observations
      GROUP BY camera_id,branch_id,zone_id,zone_name,zone_revision,local_day,local_hour
    ), hourly_crossings AS (
      SELECT local_hour,sum(crossings) crossings FROM crossing_bins WHERE period='current' GROUP BY 1
    ), hourly_analysis AS (
      SELECT h.hour, h.hour>=8 AND h.hour<21 AS in_scope,
        coalesce(c.crossings,0) crossings, coalesce(p.initial,0) initial,coalesce(p.additional,0) additional
      FROM generate_series(0,23) h(hour) LEFT JOIN hourly_crossings c ON c.local_hour=h.hour
      LEFT JOIN hourly_photos p ON p.local_hour=h.hour
    )
    SELECT jsonb_build_object(
      'densities',coalesce((SELECT jsonb_agg(to_jsonb(d) ORDER BY kind,bin) FROM density_bins d),'[]'::jsonb),
      'area_rhythm',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY local_day,local_hour,camera_id,zone_id,zone_revision) FROM area_rhythm a),'[]'::jsonb),
      'hourly_analysis',coalesce((SELECT jsonb_agg(to_jsonb(h) ORDER BY hour) FROM hourly_analysis h),'[]'::jsonb),
      'bins',coalesce((SELECT jsonb_agg(jsonb_build_array(period,camera_id,branch_id,certified,
        local_day,local_hour,rule_revision,opening_hour,closing_hour,crossings,expected_seconds,covered_seconds))
        FROM transport_bins),'[]'::jsonb),
      'areas',coalesce((SELECT jsonb_agg(to_jsonb(a) || coalesce(to_jsonb(p),'{}'::jsonb)
        || jsonb_build_object('expected_seconds',c.expected_seconds,'covered_seconds',c.covered_seconds)
        ORDER BY a.period,a.camera_id,a.zone_id,a.zone_revision)
        FROM area_episodes a LEFT JOIN area_photos p USING(period,camera_id,branch_id,zone_id,zone_revision)
        LEFT JOIN area_coverage c USING(period,camera_id,branch_id,zone_revision)), '[]'::jsonb),
      'branches',coalesce((SELECT jsonb_agg(jsonb_build_object('id',id,'name',name) ORDER BY name)
        FROM operational_branches),'[]'::jsonb),
      'sources',coalesce((SELECT jsonb_agg(jsonb_build_object('id',s.camera_id,'label',s.label,'branch_id',s.branch_id,
        'color',coalesce(c.color,'slate'))
        ORDER BY s.label,s.camera_id,s.branch_id) FROM (
          SELECT DISTINCT ON (camera_id,branch_id) camera_id,label,branch_id
          FROM revisions WHERE effective_from<$2 AND effective_until>$1
          ORDER BY camera_id,branch_id,effective_from DESC
        ) s LEFT JOIN cameras c ON c.id=s.camera_id),'[]'::jsonb),
      'first_available', (SELECT min(a.crossed_at) FROM (
        SELECT camera_id,crossed_at FROM passage_events UNION ALL
        SELECT camera_id,crossed_at FROM operational_crossing_facts) a
        WHERE ($6::text='' OR a.camera_id=$6) AND EXISTS (
          SELECT 1 FROM revisions s WHERE s.camera_id=a.camera_id AND s.rule_revision>0
            AND ($5::text='' OR s.branch_id::text=$5)
            AND a.crossed_at>=s.effective_from AND a.crossed_at<s.effective_until)),
      'first_certified', (SELECT min("from") FROM operational_sources
        WHERE ($6::text='' OR camera_id=$6) AND ($5::text='' OR branch_id::text=$5)))
    """
  end
end
