defmodule Sentinel.AreaCaptures.Image do
  @moduledoc "Additional immutable snapshot within an occupancy episode; the initial image stays on Episode."
  use Ecto.Schema
  import Ecto.Changeset

  schema "area_capture_images" do
    belongs_to :episode, Sentinel.AreaCaptures.Episode
    field :capture_key, :string
    field :captured_at, :utc_datetime_usec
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

  def changeset(image, attrs) do
    image
    |> change(attrs)
    |> validate_required([
      :episode_id,
      :capture_key,
      :captured_at,
      :snapshot_key,
      :width,
      :height,
      :byte_size,
      :quality,
      :engine,
      :generation,
      :counts
    ])
    |> validate_number(:width, greater_than: 0, less_than_or_equal_to: 1280)
    |> validate_number(:height, greater_than: 0, less_than_or_equal_to: 1280)
    |> validate_number(:byte_size, greater_than: 0, less_than_or_equal_to: 8_388_608)
    |> validate_inclusion(:quality, ~w(principal secundaria))
    |> validate_format(:snapshot_key, ~r/\A[0-9a-f]{64}\.jpg\z/)
    |> validate_format(:capture_key, ~r/\A[0-9a-f]{64}\z/)
    |> foreign_key_constraint(:episode_id)
    |> unique_constraint(:capture_key)
    |> unique_constraint(:snapshot_key)
    |> check_constraint(:width, name: :area_capture_image_dimensions)
    |> check_constraint(:quality, name: :area_capture_image_source)
  end
end
