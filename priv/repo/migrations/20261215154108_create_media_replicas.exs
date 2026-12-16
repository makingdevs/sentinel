defmodule Sentinel.Repo.Migrations.CreateMediaReplicas do
  use Ecto.Migration

  def change do
    create table(:media_replicas) do
      add :namespace, :string, null: false
      add :key, :string, null: false
      add :identity, :string, null: false
      add :target, :map, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:media_replicas, [:identity])
    create index(:media_replicas, [:namespace, :key])
  end
end
