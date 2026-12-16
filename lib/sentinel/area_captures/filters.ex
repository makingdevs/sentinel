defmodule Sentinel.AreaCaptures.Filters do
  @moduledoc "Validated local calendar dates and historical identifiers; no dependency on current zone configuration."
  use Ecto.Schema
  import Ecto.Changeset
  @primary_key false
  embedded_schema do
    field :camera_id, :string, default: ""
    field :zone_id, :string, default: ""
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

    %__MODULE__{from: today, until: today}
    |> cast(
      attrs,
      [
        :camera_id,
        :zone_id,
        :from,
        :until,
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
    |> validate_required([:from, :until])
    |> validate_length(:camera_id, max: 128)
    |> validate_format(:camera_id, ~r/\A[a-zA-Z0-9_.-]*\z/)
    |> validate_change(:zone_id, fn :zone_id, id ->
      if id == "" or match?({:ok, _}, Ecto.UUID.cast(id)),
        do: [],
        else: [zone_id: "área inválida"]
    end)
    |> validate_change(:until, fn :until, date ->
      if Date.compare(date, ~D[9999-12-30]) == :gt, do: [until: "fecha fuera de rango"], else: []
    end)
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

  defp validate_range(cs) do
    if cs.valid? and Date.compare(get_field(cs, :from), get_field(cs, :until)) == :gt,
      do: add_error(cs, :until, "debe ser posterior al inicio"),
      else: cs
  end

  def params(filters),
    do: Sentinel.OperationalReports.History.params(filters, [:camera_id, :zone_id, :from, :until])

  def query(filters),
    do: %{
      "scope" => filters.scope,
      "interval_from" => filters.interval_from,
      "interval_until" => filters.interval_until,
      "operational" => filters.operational,
      "branch_id" => filters.branch_id,
      "as_of" => filters.as_of,
      "hour" => filters.hour,
      "camera_id" => filters.camera_id,
      "zone_id" => filters.zone_id,
      "from" => Sentinel.LocalTime.midnight_utc(filters.from),
      "until" => Sentinel.LocalTime.midnight_utc(Date.add(filters.until, 1))
    }
end
