defmodule Sentinel.OperationalReports.History do
  @moduledoc "Optional operational measurement restrictions shared by both existing histories."
  import Ecto.Query

  def validate_scope(cs) do
    import Ecto.Changeset
    cs = validate_required(cs, [:scope])
    first = get_field(cs, :interval_from)
    last = get_field(cs, :interval_until)
    cutoff = get_field(cs, :as_of)

    cond do
      not cs.valid? ->
        cs

      first && last && DateTime.compare(first, last) != :lt ->
        add_error(cs, :interval_until, "debe ser posterior al inicio")

      last && cutoff && DateTime.compare(last, cutoff) == :gt ->
        add_error(cs, :interval_until, "el intervalo supera el corte")

      true ->
        cs
    end
  end

  def params(filters, base_keys) do
    keys =
      if filters.operational or filters.scope != "legacy",
        do:
          base_keys ++
            [:scope, :interval_from, :interval_until, :operational, :branch_id, :as_of, :hour],
        else: base_keys

    filters
    |> Map.from_struct()
    |> Map.take(keys)
    |> Enum.reject(fn {_, value} -> is_nil(value) end)
    |> Map.new(fn {key, value} -> {Atom.to_string(key), encode_param(value)} end)
  end

  defp encode_param(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp encode_param(value), do: to_string(value)

  # Only call with trusted SQL identifiers and a fixed parameter offset.
  def sql(clock, revision, offset) do
    [enabled, cutoff, hour, branch, schedule, interval_from, interval_until] =
      Enum.map(offset..(offset + 6), &"$#{&1}")

    """
    (NOT #{enabled}::boolean OR (
      #{clock} < #{cutoff}::timestamp
      AND (NOT #{schedule}::boolean OR (extract(hour FROM (#{clock}-interval '6 hours')) >= 8
        AND extract(hour FROM (#{clock}-interval '6 hours')) < 21))
      AND (#{interval_from}::timestamp IS NULL OR #{clock} >= #{interval_from})
      AND (#{interval_until}::timestamp IS NULL OR #{clock} < #{interval_until})
      AND (#{hour}::int IS NULL OR extract(hour FROM (#{clock}-interval '6 hours'))=#{hour})
      AND (#{branch}::text='' AND NOT #{schedule}::boolean OR EXISTS (SELECT 1 FROM operational_sources s WHERE s.camera_id=images.camera_id
        AND (#{branch}::text='' OR s.branch_id::text=#{branch})
        AND ((s."from" <= #{clock} AND (s.until IS NULL OR s.until > #{clock}) AND s.#{if String.ends_with?(revision, "rule_revision"), do: "rule_revision", else: "zone_revision"}=#{revision})
          OR (#{clock} < s."from" AND NOT EXISTS (SELECT 1 FROM operational_sources older
            WHERE older.camera_id=s.camera_id AND (older."from",older.id)<(s."from",s.id))))))))
    """
  end

  def sql_params(filters) do
    [
      filters["operational"] == true or filters["scope"] in ~w(activity images operational),
      if(filters["as_of"], do: DateTime.to_naive(filters["as_of"])),
      filters["hour"],
      filters["branch_id"] || "",
      filters["operational"] == true or filters["scope"] == "operational",
      naive(filters["interval_from"]),
      naive(filters["interval_until"])
    ]
  end

  defp naive(nil), do: nil
  defp naive(at), do: DateTime.to_naive(at)

  def restrict(query, filters, clock, revision) do
    if filters["operational"] == true or filters["scope"] in ~w(activity images operational),
      do: restrict_selected(query, filters, clock, revision),
      else: query
  end

  defp restrict_selected(query, filters, clock, revision) do
    branch = filters["branch_id"] || ""
    cutoff = filters["as_of"]
    hour = filters["hour"]

    clock =
      if clock == :crossed_at and filters["scope"] == "images",
        do: dynamic([e], fragment("COALESCE(?, ?)", e.snapshot_received_at, e.crossed_at)),
        else: dynamic([e], field(e, ^clock))

    schedule? = filters["operational"] == true or filters["scope"] == "operational"

    restriction =
      dynamic(
        [e],
        ^clock < ^cutoff and
          (not (^schedule?) or
             (fragment("extract(hour from (? - interval '6 hours')) >= 8", ^clock) and
                fragment("extract(hour from (? - interval '6 hours')) < 21", ^clock)))
      )

    query = where(query, ^restriction)

    query =
      if hour,
        do:
          where(
            query,
            ^dynamic(
              [e],
              fragment("extract(hour from (? - interval '6 hours')) = ?", ^clock, ^hour)
            )
          ),
        else: query

    query =
      Enum.reduce([{"interval_from", :from}, {"interval_until", :until}], query, fn {key, side},
                                                                                    q ->
        case filters[key] do
          nil -> q
          at when side == :from -> where(q, ^dynamic(^clock >= ^at))
          at -> where(q, ^dynamic(^clock < ^at))
        end
      end)

    if branch == "" and not schedule? do
      query
    else
      restriction =
        dynamic(
          [e],
          fragment(
            """
            EXISTS (SELECT 1 FROM operational_sources s WHERE s.camera_id=?
              AND (?='' OR s.branch_id::text=?)
              AND ((s."from" <= ? AND (s.until IS NULL OR s.until > ?) AND
                CASE WHEN ?='rule_revision' THEN s.rule_revision ELSE s.zone_revision END=?)
                OR (? < s."from" AND NOT EXISTS (SELECT 1 FROM operational_sources older
                  WHERE older.camera_id=s.camera_id AND (older."from",older.id)<(s."from",s.id))))
              AND (? != 'rule_revision' OR s.rule_revision > 0))
            """,
            e.camera_id,
            ^branch,
            ^branch,
            ^clock,
            ^clock,
            ^to_string(revision),
            field(e, ^revision),
            ^clock,
            ^to_string(revision)
          )
        )

      where(query, ^restriction)
    end
  end
end
