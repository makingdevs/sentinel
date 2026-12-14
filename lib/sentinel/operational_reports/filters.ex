defmodule Sentinel.OperationalReports.Filters do
  @moduledoc "Bounded CST calendar range and reproducible cutoff for reports and exports."
  use Ecto.Schema
  import Ecto.Changeset
  alias Sentinel.LocalTime
  @primary_key false
  embedded_schema do
    field :from, :date
    field :until, :date
    field :branch_id, :string, default: ""
    field :camera_id, :string, default: ""
    field :zone_id, :string, default: ""
    field :granularity, :string, default: "day"
    field :rank_by, :string, default: "crossings"
    field :as_of, :utc_datetime_usec
  end

  def changeset(attrs, now \\ DateTime.utc_now()) do
    %__MODULE__{from: LocalTime.date(now), until: LocalTime.date(now), as_of: now}
    |> cast(
      attrs,
      [:from, :until, :branch_id, :camera_id, :zone_id, :granularity, :rank_by, :as_of],
      empty_values: []
    )
    |> validate_required([:from, :until, :as_of, :granularity])
    |> validate_inclusion(:granularity, ~w(hour day))
    |> validate_inclusion(:rank_by, ~w(crossings variation))
    |> validate_selections()
    |> validate_window(now)
  end

  defp validate_selections(cs) do
    Enum.reduce([:branch_id, :camera_id, :zone_id], cs, fn field, cs ->
      if is_binary(get_field(cs, field)) do
        cs
        |> validate_length(field, max: 128)
        |> validate_format(
          field,
          if(field == :branch_id, do: ~r/\A[0-9]*\z/, else: ~r/\A[a-zA-Z0-9_.-]*\z/)
        )
      else
        add_error(cs, field, "selección inválida")
      end
    end)
  end

  defp validate_window(%{valid?: false} = cs, _now), do: cs

  defp validate_window(cs, now) do
    first = get_field(cs, :from)
    last = get_field(cs, :until)
    cutoff = get_field(cs, :as_of)
    days = Date.diff(last, first)

    cond do
      first.year < 2 or days < 0 or days > 92 ->
        add_error(cs, :until, "elige entre 1 y 93 días")

      Date.compare(last, LocalTime.date(cutoff)) == :gt ->
        add_error(cs, :until, "la fecha supera el corte")

      DateTime.compare(cutoff, now) == :gt ->
        add_error(cs, :as_of, "el corte no puede ser futuro")

      true ->
        cs
    end
  end

  def params(filters) do
    %{
      "from" => Date.to_iso8601(filters.from),
      "until" => Date.to_iso8601(filters.until),
      "branch_id" => filters.branch_id,
      "camera_id" => filters.camera_id,
      "zone_id" => filters.zone_id,
      "granularity" => filters.granularity,
      "rank_by" => filters.rank_by,
      "as_of" => DateTime.to_iso8601(filters.as_of)
    }
  end

  def windows(filters) do
    days = Date.diff(filters.until, filters.from) + 1
    shift = div(days + 6, 7) * 7
    from = LocalTime.midnight_utc(filters.from)
    ending = LocalTime.midnight_utc(Date.add(filters.until, 1))
    until = if DateTime.compare(ending, filters.as_of) == :gt, do: filters.as_of, else: ending

    %{
      from: from,
      until: until,
      base_from: DateTime.add(from, -shift * 86_400),
      base_until: DateTime.add(until, -shift * 86_400),
      shift_days: shift
    }
  end
end
