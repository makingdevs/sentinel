defmodule Sentinel.AreaCaptures.Episode do
  @moduledoc "Durable occupancy history; camera and embedded zone identifiers are historical snapshots."
  use Ecto.Schema
  import Ecto.Changeset

  schema "area_capture_episodes" do
    field :camera_id, :string
    field :zone_id, :string
    field :zone_name, :string
    field :zone_revision, :integer
    field :episode_key, Ecto.UUID
    field :started_at, :utc_datetime_usec
    field :last_seen_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    field :snapshot_key, :string
    field :width, :integer
    field :height, :integer
    field :byte_size, :integer
    field :quality, :string
    field :engine, :string
    field :generation, :string
    field :counts, :map
    timestamps(type: :utc_datetime_usec)
  end

  # Internal attributes only, never form params or camera/zone associations.
  def changeset(episode, attrs) do
    episode
    |> change(attrs)
    |> validate_required([
      :camera_id,
      :zone_id,
      :zone_name,
      :zone_revision,
      :episode_key,
      :started_at,
      :last_seen_at,
      :snapshot_key,
      :width,
      :height,
      :byte_size,
      :quality,
      :engine,
      :generation,
      :counts
    ])
    |> validate_number(:zone_revision, greater_than_or_equal_to: 0)
    |> validate_number(:width, greater_than: 0, less_than_or_equal_to: 1280)
    |> validate_number(:height, greater_than: 0, less_than_or_equal_to: 1280)
    |> validate_number(:byte_size, greater_than: 0, less_than_or_equal_to: 8_388_608)
    |> validate_inclusion(:quality, ~w(principal secundaria))
    |> validate_format(:snapshot_key, ~r/\A[0-9a-f]{64}\.jpg\z/)
    |> check_constraint(:last_seen_at, name: :area_capture_times)
    |> check_constraint(:width, name: :area_capture_dimensions)
    |> check_constraint(:quality, name: :area_capture_source)
    |> unique_constraint(:episode_key)
    |> unique_constraint(:snapshot_key)
    |> unique_constraint(:zone_id, name: :area_capture_one_open)
  end
end
