defmodule Sentinel.LocalTimeTest do
  use ExUnit.Case, async: true
  alias Sentinel.LocalTime

  test "Spanish calendar dates retain CST boundaries and ISO machine output" do
    assert LocalTime.display_date(~D[2026-12-14]) == "lunes 14 diciembre 2026"
    assert LocalTime.display_date(~U[2027-01-01 05:59:59Z]) == "jueves 31 diciembre 2026"
    assert LocalTime.display_date(~U[2027-01-01 06:00:00Z]) == "viernes 1 enero 2027"

    assert LocalTime.display_range(~D[2026-12-31], ~D[2027-01-01]) ==
             "jueves 31 diciembre 2026 al viernes 1 enero 2027"

    assert LocalTime.format(~U[2027-01-01 06:00:00Z]) == "2027-01-01 00:00:00"
  end
end
