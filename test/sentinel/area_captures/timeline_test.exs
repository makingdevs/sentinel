defmodule Sentinel.AreaCaptures.TimelineTest do
  use Sentinel.DataCase, async: true
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.AreaCaptures.{Filters, Timeline}
  alias Sentinel.LocalTime

  defp query(from, until \\ nil) do
    Filters.changeset(%{
      "from" => Date.to_iso8601(from),
      "until" => Date.to_iso8601(until || from)
    })
    |> Ecto.Changeset.apply_changes()
    |> Filters.query()
  end

  defp episode(at, attrs \\ %{}) do
    at = %{at | microsecond: {elem(at.microsecond, 0), 6}}
    episode_fixture(Map.merge(%{started_at: at, last_seen_at: at, ended_at: at}, attrs))
  end

  test "five-minute bins count episode starts with exclusive bounds, camera and historical area filters" do
    day = LocalTime.today()
    q = query(day)
    at = q["from"]
    zone = Ecto.UUID.generate()
    episode(at, %{camera_id: "a", zone_id: zone})
    episode(DateTime.add(at, 299), %{camera_id: "b"})
    episode(DateTime.add(at, 300), %{camera_id: "a", zone_id: zone})
    episode(DateTime.add(at, -1))
    episode(q["until"])
    {:ok, data} = Timeline.activity(q)
    assert data.count == 288
    assert data.step == 300
    assert data.total == 3
    assert data.peak == 2
    assert Enum.at(data.bins, 0).count == 2
    assert Enum.at(data.bins, 1).count == 1
    assert data.legend == [{"a", 2}, {"b", 1}]
    {:ok, selected} = Timeline.selection(q, "1")
    assert selected.from == DateTime.add(at, 300)
    assert selected.until == DateTime.add(at, 600)
    {:ok, filtered} = Timeline.activity(Map.merge(q, %{"camera_id" => "a", "zone_id" => zone}))
    assert filtered.total == 2
    assert filtered.legend == [{"a", 2}]
  end

  test "adaptive ranges stay bounded and chart counts include all gallery pages" do
    q = query(LocalTime.today())
    for _ <- 1..30, do: episode(q["from"])
    {:ok, data} = Timeline.activity(q)
    assert data.total == 30
    assert Enum.sum(Enum.map(data.bins, & &1.count)) == 30

    for days <- [7, 90, 365, 3650] do
      q = query(LocalTime.today(), Date.add(LocalTime.today(), days - 1))
      {:ok, data} = Timeline.activity(q)
      assert data.count <= 288
      assert length(data.bins) == data.count
      assert hd(data.bins).from == q["from"]
      assert List.last(data.bins).until == q["until"]
      assert data.total == 30
    end
  end

  test "empty ranges and malformed selections/filters are safe" do
    q = query(LocalTime.today())
    assert {:ok, %{total: 0, peak: 1, count: 288}} = Timeline.activity(q)

    for value <- ["oops", "-1", "288", ["1"], %{}, 1.5],
        do: assert(Timeline.selection(q, value) == {:error, :invalid_selection})

    assert Timeline.selection(q, nil) == {:ok, nil}
    assert {:error, :invalid_range} = Timeline.activity(%{})
    assert {:error, :invalid_filters} = Timeline.activity(Map.put(q, "camera_id", ["a"]))
  end
end
