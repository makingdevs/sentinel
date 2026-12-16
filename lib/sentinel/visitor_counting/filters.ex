defmodule Sentinel.VisitorCounting.Filters do
  @moduledoc "Validated Mexico City calendar-day history filters. End date is inclusive in the form."
  use Ecto.Schema
  import Ecto.Changeset
  @primary_key false
  embedded_schema do
    field :camera_id, :string, default: ""
    field :direction, :string, default: ""
    field :mode, :string, default: "range"
    field :day, :date
    field :scope, :string, default: "legacy"
    field :interval_from, :utc_datetime_usec
    field :interval_until, :utc_datetime_usec
    field :operational, :boolean, default: false
    field :branch_id, :string, default: ""
    field :as_of, :utc_datetime_usec
    field :hour, :integer
    field :from, :date
    field :until, :date
  end

  def changeset(attrs) do
    today = Sentinel.LocalTime.today()

    %__MODULE__{from: today, until: today, day: today}
    |> cast(
      attrs,
      [
        :camera_id,
        :direction,
        :from,
        :until,
        :mode,
        :day,
        :scope,
        :interval_from,
        :interval_until,
        :operational,
        :branch_id,
        :as_of,
        :hour
      ],
      empty_values: []
    )
    |> validate_required([:from, :until, :day, :mode])
    |> validate_inclusion(:mode, ["daily", "range"])
    |> validate_inclusion(:direction, ["", "entry", "exit"])
    |> validate_length(:camera_id, max: 128)
    |> validate_format(:camera_id, ~r/\A[a-zA-Z0-9_.-]*\z/)
    |> validate_length(:branch_id, max: 20)
    |> validate_format(:branch_id, ~r/\A[0-9]*\z/)
    |> validate_number(:hour, greater_than_or_equal_to: 0, less_than: 24)
    |> validate_inclusion(:scope, ~w(legacy activity images operational))
    |> require_cutoff()
    |> Sentinel.OperationalReports.History.validate_scope()
    |> validate_range()
  end

  defp require_cutoff(cs) do
    if get_field(cs, :operational) or get_field(cs, :scope) != "legacy",
      do: validate_required(cs, [:as_of]),
      else: cs
  end

  defp validate_range(changeset) do
    if changeset.valid? and
         Date.compare(get_field(changeset, :from), get_field(changeset, :until)) == :gt,
       do: add_error(changeset, :until, "debe ser posterior al inicio"),
       else: changeset
  end

  def params(filters),
    do:
      Sentinel.OperationalReports.History.params(filters, [
        :camera_id,
        :direction,
        :from,
        :until,
        :mode,
        :day
      ])

  def query(filters) do
    %{
      "scope" => filters.scope,
      "interval_from" => filters.interval_from,
      "interval_until" => filters.interval_until,
      "operational" => filters.operational,
      "branch_id" => filters.branch_id,
      "as_of" => filters.as_of,
      "hour" => filters.hour,
      "camera_id" => filters.camera_id,
      "direction" => filters.direction,
      "from" => Sentinel.LocalTime.midnight_utc(filters.from),
      "until" => Sentinel.LocalTime.midnight_utc(Date.add(filters.until, 1))
    }
  end
end
