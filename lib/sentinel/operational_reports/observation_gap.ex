defmodule Sentinel.OperationalReports.ObservationGap do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  schema "operational_observation_gaps" do
    field :camera_id, :string
    field :kind, :string
    field :from, :utc_datetime_usec
    field :until, :utc_datetime_usec
  end

  def changeset(gap, attrs) do
    gap
    |> change(attrs)
    |> validate_required([:camera_id, :kind, :from, :until])
    |> validate_inclusion(:kind, ~w(crossings areas))
    |> check_constraint(:until, name: :operational_gap_window)
  end
end
