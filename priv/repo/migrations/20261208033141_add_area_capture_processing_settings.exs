defmodule Sentinel.Repo.Migrations.AddAreaCaptureProcessingSettings do
  use Ecto.Migration

  def change do
    alter table(:detection_zone_sets) do
      add :capture_enabled, :boolean, null: false, default: false
      add :capture_engine, :string, null: false, default: "elixir"
    end

    create constraint(:detection_zone_sets, :area_capture_engine,
             check: "capture_engine IN ('elixir', 'python')"
           )

    create index(:detection_zone_sets, [:capture_enabled])
  end
end
