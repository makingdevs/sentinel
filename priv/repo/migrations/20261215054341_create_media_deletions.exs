defmodule Sentinel.Repo.Migrations.CreateMediaDeletions do
  use Ecto.Migration

  def change do
    create table(:media_deletions) do
      add :namespace, :string, null: false
      add :key, :text, null: false
      add :kind, :string, null: false, default: "object"
      add :identity, :string, null: false
      add :target, :map, null: false
      add :next_attempt_at, :utc_datetime, null: false
      add :attempts, :integer, null: false, default: 0
      add :last_error, :string
      timestamps(type: :utc_datetime)
    end

    create unique_index(:media_deletions, [:identity])
    create index(:media_deletions, [:next_attempt_at, :id])

    create constraint(:media_deletions, :media_deletion_namespace,
             check: "namespace IN ('area_captures', 'visitor_snapshots', 'hls')"
           )

    create constraint(:media_deletions, :media_deletion_kind,
             check: "kind IN ('object', 'prefix')"
           )
  end
end
