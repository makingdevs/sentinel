defmodule Sentinel.OperationalReports.Source do
  @moduledoc "Effective revision of disjoint sidewalk and area sources; internal attributes only."
  use Ecto.Schema
  import Ecto.Changeset

  schema "operational_sources" do
    field :camera_id, :string
    belongs_to :branch, Sentinel.OperationalReports.Branch
    field :label, :string
    field :crossings, :boolean, default: false
    field :areas, :boolean, default: false
    field :rule_revision, :integer, default: 0
    field :zone_revision, :integer, default: 0
    field :from, :utc_datetime_usec
    field :until, :utc_datetime_usec
    field :opening_hour, :integer, default: 8
    field :closing_hour, :integer, default: 21
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(source, attrs) do
    source
    |> change(attrs)
    |> validate_required([:camera_id, :branch_id, :label, :from, :opening_hour, :closing_hour])
    |> validate_number(:opening_hour, greater_than_or_equal_to: 0, less_than: 24)
    |> validate_number(:closing_hour, greater_than: 0, less_than_or_equal_to: 24)
    |> foreign_key_constraint(:branch_id)
    |> unique_constraint(:camera_id)
    |> check_constraint(:until, name: :operational_source_window)
  end
end
