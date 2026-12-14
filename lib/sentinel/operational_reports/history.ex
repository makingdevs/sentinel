defmodule Sentinel.OperationalReports.History do
  @moduledoc "Optional operational measurement restrictions shared by both existing histories."
  import Ecto.Query

  def params(filters, base_keys) do
    keys =
      if filters.operational,
        do: base_keys ++ [:operational, :branch_id, :as_of, :hour],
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
    [enabled, cutoff, hour, branch] = Enum.map(offset..(offset + 3), &"$#{&1}")

    """
    (NOT #{enabled}::boolean OR (
      #{clock} < #{cutoff}::timestamp
      AND extract(hour FROM (#{clock}-interval '6 hours')) >= 8
      AND extract(hour FROM (#{clock}-interval '6 hours')) < 21
      AND (#{hour}::int IS NULL OR extract(hour FROM (#{clock}-interval '6 hours'))=#{hour})
      AND EXISTS (SELECT 1 FROM operational_sources s WHERE s.camera_id=images.camera_id
        AND (#{branch}::text='' OR s.branch_id::text=#{branch})
        AND ((s."from" <= #{clock} AND (s.until IS NULL OR s.until > #{clock}) AND s.zone_revision=#{revision})
          OR (#{clock} < s."from" AND NOT EXISTS (SELECT 1 FROM operational_sources older
            WHERE older.camera_id=s.camera_id AND (older."from",older.id)<(s."from",s.id)))))))
    """
  end

  def sql_params(filters) do
    [
      filters["operational"] == true,
      if(filters["as_of"], do: DateTime.to_naive(filters["as_of"])),
      filters["hour"],
      filters["branch_id"] || ""
    ]
  end

  def restrict(query, %{"operational" => true} = filters, clock, revision) do
    branch = filters["branch_id"] || ""
    cutoff = filters["as_of"]
    hour = filters["hour"]

    query =
      where(
        query,
        [e],
        field(e, ^clock) < ^cutoff and
          fragment("extract(hour from (? - interval '6 hours')) >= 8", field(e, ^clock)) and
          fragment("extract(hour from (? - interval '6 hours')) < 21", field(e, ^clock))
      )

    query =
      if hour,
        do:
          where(
            query,
            [e],
            fragment("extract(hour from (? - interval '6 hours')) = ?", field(e, ^clock), ^hour)
          ),
        else: query

    where(
      query,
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
        field(e, ^clock),
        field(e, ^clock),
        ^to_string(revision),
        field(e, ^revision),
        field(e, ^clock),
        ^to_string(revision)
      )
    )
  end

  def restrict(query, _, _, _), do: query
end
