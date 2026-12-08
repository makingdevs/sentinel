defmodule Sentinel.Repo.Migrations.CreateAreaCaptureImages do
  use Ecto.Migration

  def change do
    create table(:area_capture_images) do
      add :episode_id, references(:area_capture_episodes, on_delete: :restrict), null: false
      add :capture_key, :string, null: false
      add :captured_at, :utc_datetime_usec, null: false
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

    create unique_index(:area_capture_images, [:capture_key])
    create unique_index(:area_capture_images, [:snapshot_key])
    create index(:area_capture_images, [:episode_id, :captured_at, :id])
    create index(:area_capture_images, [:captured_at, :id])

    create constraint(:area_capture_images, :area_capture_image_dimensions,
             check:
               "width BETWEEN 1 AND 1280 AND height BETWEEN 1 AND 1280 AND byte_size BETWEEN 1 AND 8388608"
           )

    create constraint(:area_capture_images, :area_capture_image_source,
             check: "quality IN ('principal', 'secundaria')"
           )
  end
end
