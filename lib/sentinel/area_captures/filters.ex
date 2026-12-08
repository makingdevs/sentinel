defmodule Sentinel.AreaCaptures.Filters do
  @moduledoc "Validated local calendar dates and historical identifiers; no dependency on current zone configuration."
  use Ecto.Schema
  import Ecto.Changeset
  @primary_key false
  embedded_schema do
    field :camera_id, :string, default: ""
    field :zone_id, :string, default: ""
    field :from, :date
    field :until, :date
  end

  def changeset(attrs) do
    today = Sentinel.LocalTime.today()

    %__MODULE__{from: today, until: today}
    |> cast(attrs, [:camera_id, :zone_id, :from, :until], empty_values: [])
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
    |> validate_range()
  end

  defp validate_range(cs) do
    if cs.valid? and Date.compare(get_field(cs, :from), get_field(cs, :until)) == :gt,
      do: add_error(cs, :until, "debe ser posterior al inicio"),
      else: cs
  end

  def query(filters),
    do: %{
      "camera_id" => filters.camera_id,
      "zone_id" => filters.zone_id,
      "from" => Sentinel.LocalTime.midnight_utc(filters.from),
      "until" => Sentinel.LocalTime.midnight_utc(Date.add(filters.until, 1))
    }
end
