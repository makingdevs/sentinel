defmodule Sentinel.MediaStorage.Replica do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  schema "media_replicas" do
    field :namespace, Ecto.Enum, values: [:area_captures, :visitor_snapshots]
    field :key, :string
    field :identity, :string
    field :target, :map
    timestamps(type: :utc_datetime)
  end

  def changeset(replica, attrs) do
    replica
    |> change(attrs)
    |> validate_required([:namespace, :key, :identity, :target])
    |> unique_constraint(:identity)
  end
end
