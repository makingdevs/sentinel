defmodule Sentinel.Repo.Migrations.CreateOperationalReporting do
  use Ecto.Migration

  def change do
    create table(:operational_branches) do
      add :name, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:operational_branches, [:name])

    create table(:operational_sources) do
      add :camera_id, :string, null: false
      add :branch_id, references(:operational_branches, on_delete: :restrict), null: false
      add :label, :string, null: false
      add :crossings, :boolean, null: false, default: false
      add :areas, :boolean, null: false, default: false
      add :rule_revision, :integer, null: false, default: 0
      add :zone_revision, :integer, null: false, default: 0
      add :from, :utc_datetime_usec, null: false
      add :until, :utc_datetime_usec
      add :opening_hour, :integer, null: false, default: 8
      add :closing_hour, :integer, null: false, default: 21
      timestamps(type: :utc_datetime_usec)
    end

    create index(:operational_sources, [:branch_id])
    create index(:operational_sources, [:camera_id, :from])
    create unique_index(:operational_sources, [:camera_id], where: "until IS NULL")

    create constraint(:operational_sources, :operational_source_window,
             check:
               "(until IS NULL OR until >= \"from\") AND opening_hour >= 0 AND closing_hour <= 24 AND opening_hour < closing_hour"
           )

    create table(:operational_coverage) do
      add :source_id, references(:operational_sources, on_delete: :restrict), null: false
      add :kind, :string, null: false
      add :from, :utc_datetime_usec, null: false
      add :until, :utc_datetime_usec, null: false
    end

    create index(:operational_coverage, [:source_id, :kind, :from])

    create constraint(:operational_coverage, :operational_coverage_window,
             check: "\"until\" > \"from\" AND kind IN ('crossings', 'areas')"
           )

    create table(:operational_crossing_facts, primary_key: false) do
      add :dedupe_key, :string, primary_key: true
      add :camera_id, :string, null: false
      add :rule_revision, :integer, null: false
      add :crossed_at, :utc_datetime_usec, null: false
      add :direction, :string, null: false
    end

    create index(:operational_crossing_facts, [:camera_id, :crossed_at])
    create index(:operational_crossing_facts, [:crossed_at])

    create table(:operational_hourly_crossings) do
      add :camera_id, :string, null: false
      add :rule_revision, :integer, null: false
      add :hour, :utc_datetime_usec, null: false
      add :count, :bigint, null: false
    end

    create unique_index(:operational_hourly_crossings, [:camera_id, :rule_revision, :hour])
    create index(:operational_hourly_crossings, [:hour])

    create constraint(:operational_hourly_crossings, :operational_positive_count,
             check: "count > 0"
           )
  end
end
