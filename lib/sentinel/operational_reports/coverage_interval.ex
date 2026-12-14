defmodule Sentinel.OperationalReports.CoverageInterval do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  schema "operational_coverage" do
    belongs_to :source, Sentinel.OperationalReports.Source
    field :kind, :string
    field :from, :utc_datetime_usec
    field :until, :utc_datetime_usec
  end

  def changeset(interval, attrs) do
    interval
    |> change(attrs)
    |> validate_required([:source_id, :kind, :from, :until])
    |> validate_inclusion(:kind, ~w(crossings areas))
    |> foreign_key_constraint(:source_id)
    |> check_constraint(:until, name: :operational_coverage_window)
  end
end
