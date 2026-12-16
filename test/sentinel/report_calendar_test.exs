defmodule Sentinel.ReportCalendarTest do
  use ExUnit.Case, async: true
  alias Sentinel.OperationalReports.Filters

  test "month and year boundaries keep inclusive 93-day bounds and CST cutoff" do
    now = ~U[2027-01-01 05:59:59.000000Z]
    assert Filters.changeset(%{"from" => "2026-09-30", "until" => "2026-12-31"}, now).valid?
    refute Filters.changeset(%{"from" => "2026-09-29", "until" => "2026-12-31"}, now).valid?
    refute Filters.changeset(%{"from" => "2027-01-01", "until" => "2027-01-01"}, now).valid?
    refute Filters.changeset(%{"from" => "2026-12-31", "until" => "2026-12-30"}, now).valid?
    after_midnight = ~U[2027-01-01 06:00:00.000000Z]
    cs = Filters.changeset(%{}, after_midnight)
    filters = Ecto.Changeset.apply_changes(cs)
    assert filters.from == ~D[2027-01-01]
    assert filters.until == ~D[2027-01-01]
    assert DateTime.compare(Filters.windows(filters).from, after_midnight) == :eq
  end

  test "scoped history rejects unknown scope, reversed interval and interval beyond cutoff" do
    attrs = %{
      "scope" => "activity",
      "as_of" => "2026-12-10T18:00:00Z",
      "interval_from" => "2026-12-10T17:00:00Z",
      "interval_until" => "2026-12-10T18:00:00Z"
    }

    for module <- [Sentinel.AreaCaptures.Filters, Sentinel.VisitorCounting.Filters] do
      assert module.changeset(attrs).valid?
      refute module.changeset(Map.put(attrs, "scope", "invalid")).valid?
      refute module.changeset(Map.put(attrs, "interval_from", "2026-12-10T19:00:00Z")).valid?
      refute module.changeset(Map.put(attrs, "interval_until", "2026-12-10T19:00:00Z")).valid?
      refute module.changeset(Map.put(attrs, "scope", nil)).valid?
    end
  end
end
