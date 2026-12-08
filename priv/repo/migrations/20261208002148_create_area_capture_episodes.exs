defmodule Sentinel.Repo.Migrations.CreateAreaCaptureEpisodes do
  use Ecto.Migration

  def change do
    create table(:area_capture_episodes) do
      add :camera_id, :string, null: false
      add :zone_id, :string, null: false
      add :zone_name, :string, null: false
      add :zone_revision, :integer, null: false
      add :episode_key, :uuid, null: false
      add :started_at, :utc_datetime_usec, null: false
      add :last_seen_at, :utc_datetime_usec, null: false
      add :ended_at, :utc_datetime_usec
      add :snapshot_key, :string, null: false
      add :width, :integer, null: false
      add :height, :integer, null: false
      add :byte_size, :integer, null: false
      add :quality, :string, null: false
      add :engine, :string, null: false
      add :generation, :string, null: false
      add :counts, :map, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:area_capture_episodes, [:episode_key])
    create unique_index(:area_capture_episodes, [:snapshot_key])

    create unique_index(:area_capture_episodes, [:camera_id, :zone_id],
             where: "ended_at IS NULL",
             name: :area_capture_one_open
           )

    create index(:area_capture_episodes, [:started_at, :id])
    create index(:area_capture_episodes, [:camera_id, :zone_id, :started_at])
    create index(:area_capture_episodes, [:zone_id, :started_at])

    create constraint(:area_capture_episodes, :area_capture_times,
             check:
               "last_seen_at >= started_at AND (ended_at IS NULL OR ended_at >= last_seen_at)"
           )

    create constraint(:area_capture_episodes, :area_capture_dimensions,
             check:
               "width BETWEEN 1 AND 1280 AND height BETWEEN 1 AND 1280 AND byte_size BETWEEN 1 AND 8388608"
           )

    create constraint(:area_capture_episodes, :area_capture_source,
             check: "zone_revision >= 0 AND quality IN ('principal', 'secundaria')"
           )
  end
end
