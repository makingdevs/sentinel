defmodule Sentinel.OperationalReports.Archive do
  @moduledoc "Transactional retention watermark: only newly archived dedupe keys increment hourly components."
  alias Sentinel.Repo

  @doc "Call inside the retention transaction, after locking the selected raw rows."
  def preserve!(ids) do
    Repo.query!(
      """
      WITH preserved AS (
        INSERT INTO operational_crossing_facts(dedupe_key,camera_id,rule_revision,crossed_at,direction)
        SELECT dedupe_key,camera_id,rule_revision,crossed_at,direction
        FROM passage_events WHERE id=ANY($1::bigint[])
        ON CONFLICT(dedupe_key) DO NOTHING
        RETURNING camera_id,rule_revision,crossed_at
      )
      INSERT INTO operational_hourly_crossings(camera_id,rule_revision,hour,count)
      SELECT camera_id,rule_revision,date_trunc('hour',crossed_at),count(*)
      FROM preserved GROUP BY camera_id,rule_revision,date_trunc('hour',crossed_at)
      ON CONFLICT(camera_id,rule_revision,hour)
      DO UPDATE SET count=operational_hourly_crossings.count+EXCLUDED.count
      """,
      [ids]
    )

    :ok
  end
end
