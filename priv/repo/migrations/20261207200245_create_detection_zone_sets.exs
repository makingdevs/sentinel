defmodule Sentinel.Repo.Migrations.CreateDetectionZoneSets do
  use Ecto.Migration

  def change do
    create table(:detection_zone_sets) do
      add :camera_id, references(:cameras, type: :string, on_delete: :delete_all), null: false
      add :revision, :integer, null: false, default: 1
      add :zones, :map, null: false, default: "[]"
      timestamps(type: :utc_datetime)
    end

    create unique_index(:detection_zone_sets, [:camera_id])
  end
end
