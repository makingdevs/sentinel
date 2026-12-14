defmodule Sentinel.OperationalReports.Branch do
  @moduledoc "Stable branch identity, independent of a camera's current location."
  use Ecto.Schema
  import Ecto.Changeset

  schema "operational_branches" do
    field :name, :string
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(branch, attrs) do
    branch
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> validate_length(:name, max: 255)
    |> unique_constraint(:name)
  end
end
