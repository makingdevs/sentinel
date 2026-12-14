defmodule Sentinel.Repo.Migrations.CreateOperationalObservationGaps do
  use Ecto.Migration

  def change do
    create table(:operational_observation_gaps) do
      add :camera_id, :string, null: false
      add :kind, :string, null: false
      add :from, :utc_datetime_usec, null: false
      add :until, :utc_datetime_usec, null: false
    end

    create index(:operational_observation_gaps, [:camera_id, :kind, :from])

    create constraint(:operational_observation_gaps, :operational_gap_window,
             check: "\"until\" > \"from\" AND kind IN ('crossings', 'areas')"
           )
  end
end
