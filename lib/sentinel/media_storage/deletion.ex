defmodule Sentinel.MediaStorage.Deletion do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  schema "media_deletions" do
    field :namespace, Ecto.Enum, values: [:area_captures, :visitor_snapshots, :hls]
    field :key, :string
    field :kind, Ecto.Enum, values: [:object, :prefix], default: :object
    field :identity, :string
    field :target, :map
    field :next_attempt_at, :utc_datetime
    field :attempts, :integer, default: 0
    field :last_error, :string
    timestamps(type: :utc_datetime)
  end

  def changeset(deletion, attrs) do
    deletion
    |> change(attrs)
    |> validate_required([:namespace, :key, :kind, :identity, :target, :next_attempt_at])
    |> unique_constraint(:identity)
    |> check_constraint(:namespace, name: :media_deletion_namespace)
    |> check_constraint(:kind, name: :media_deletion_kind)
  end
end
