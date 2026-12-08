defmodule Sentinel.DetectionZones.ZoneSet do
  @moduledoc "An atomically saved, versioned set of image areas for one camera."
  use Ecto.Schema
  import Ecto.Changeset

  schema "detection_zone_sets" do
    field :camera_id, :string
    field :capture_enabled, :boolean, default: false
    field :capture_engine, :string, default: "elixir"
    field :revision, :integer, default: 1
    embeds_many :zones, Sentinel.DetectionZones.Zone, on_replace: :delete
    timestamps(type: :utc_datetime)
  end

  def changeset(set, attrs) do
    set
    |> cast(attrs, [])
    |> cast_embed(:zones)
    |> validate_length(:zones, max: 8, message: "máximo 8 áreas por cámara")
    |> validate_required([:camera_id])
    |> foreign_key_constraint(:camera_id)
    |> unique_constraint(:camera_id, message: "la configuración cambió; recarga antes de guardar")
    |> optimistic_lock(:revision)
  end

  def capture_changeset(set, attrs) do
    set
    |> cast(attrs, [:capture_enabled, :capture_engine])
    |> validate_required([:capture_enabled, :capture_engine])
    |> validate_inclusion(:capture_engine, ~w(elixir python))
    |> check_constraint(:capture_engine, name: :area_capture_engine)
    |> foreign_key_constraint(:camera_id)
    |> unique_constraint(:camera_id)
    |> optimistic_lock(:revision)
  end
end
