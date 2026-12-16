defmodule Sentinel.ActivityTest do
  use Sentinel.DataCase, async: true
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.{Activity, LocalTime, Repo, VisitorCounting}
  @day ~D[2026-11-19]
  @start ~U[2026-11-19 06:00:00.000000Z]
  @now ~U[2026-11-20 18:00:00.000000Z]

  defp summary(options \\ []),
    do: Activity.daily_summary(@day, Keyword.merge([as_of: @now], options))

  defp event(seconds, attrs \\ %{}) do
    key = Ecto.UUID.generate()

    {:ok, e, :inserted} =
      VisitorCounting.create_event(
        Map.merge(
          %{
            camera_id: "historic",
            rule_revision: 1,
            crossed_at: DateTime.add(@start, seconds),
            direction: "entry",
            tracking_session_id: "activity",
            track_id: 1,
            crossing_number: 1,
            confidence: 0.9,
            bbox: %{},
            snapshot_key: key,
            dedupe_key: key
          },
          attrs
        )
      )

    e
  end

  test "empty contract has bounded bins and retention warnings without claiming coverage" do
    assert {:ok, data} = summary()
    assert data["schema_version"] == 1

    assert data["totals"] == %{
             "entries" => 0,
             "exits" => 0,
             "crossings" => 0,
             "episodes" => 0,
             "captures" => 0,
             "cameras" => 0
           }

    assert length(data["bins"]) == 24
    assert data["cameras"] == []
    assert data["peak_hour"] == nil
    assert length(data["warnings"]) == 2
    assert data["retention_days"] == 7
  end

  test "business boundaries, directions, late receipts and photos never multiply" do
    event(-1)
    event(86_400)
    event(0)

    late =
      event(10, %{
        direction: "exit",
        snapshot_quality: "primary",
        snapshot_received_at: DateTime.add(@start, 90_000),
        snapshot_width: 10,
        snapshot_height: 10
      })

    event(3600, %{camera_id: "other"})

    old =
      episode_fixture(%{
        camera_id: "historic",
        started_at: DateTime.add(@start, -3600),
        last_seen_at: @start
      })

    image_fixture(old, %{captured_at: @start})
    ep = episode_fixture(%{camera_id: "historic", started_at: @start, last_seen_at: @start})
    image_fixture(ep, %{captured_at: DateTime.add(@start, 3600)})
    image_fixture(ep, %{captured_at: DateTime.add(@start, 86_400)})
    assert {:ok, data} = summary()

    assert data["totals"] == %{
             "entries" => 2,
             "exits" => 1,
             "crossings" => 3,
             "episodes" => 1,
             "captures" => 3,
             "cameras" => 2
           }

    assert data["peak_hour"] == 0
    assert hd(data["crossing_samples"])["event_id"] == late.id
    assert hd(data["crossing_samples"])["late"]
    assert Enum.sum(Enum.map(data["bins"], &(&1["entries"] + &1["exits"]))) == 3
    assert Enum.sum(Enum.map(data["bins"], &(&1["initial"] + &1["additional"]))) == 3
    assert Enum.sum(Enum.map(data["cameras"], & &1["captures"])) == 3
    assert {:ok, filtered} = summary(camera_id: "other")
    assert filtered["totals"]["crossings"] == 1
    assert filtered["totals"]["captures"] == 0
    refute inspect(data) =~ "snapshot_key"
    refute inspect(data) =~ "tracking_session"
  end

  test "catalog archives preserve history and unknown camera metadata has a fallback" do
    event(0)

    Repo.insert!(%Sentinel.Monitoring.Camera{
      id: "historic",
      branch: "Z",
      label: "Archivada",
      archived_at: @start
    })

    assert {:ok, data} = summary()
    assert hd(data["cameras"])["label"] == "Archivada"
    assert data["totals"]["crossings"] == 1
    Repo.delete_all(Sentinel.Monitoring.Camera)
    assert {:ok, data} = summary()
    assert hd(data["cameras"])["label"] == "historic"
  end

  test "samples have stable numeric ties, page limits and independent origins" do
    events =
      for n <- 1..25,
          do: event(0, %{camera_id: "cam-#{String.pad_leading(to_string(n), 2, "0")}"})

    eps = for _ <- 1..8, do: episode_fixture(%{started_at: @start, last_seen_at: @start})
    last = List.last(eps)
    images = for _ <- 1..8, do: image_fixture(last, %{captured_at: @start})
    assert {:ok, first} = summary()
    assert length(first["cameras"]) == 20
    assert first["camera_total"] == 26
    assert length(first["crossing_samples"]) == 6

    assert Enum.map(first["crossing_samples"], & &1["event_id"]) ==
             events |> Enum.reverse() |> Enum.take(6) |> Enum.map(& &1.id)

    assert Enum.map(first["area_samples"], & &1["image_id"]) ==
             images |> Enum.reverse() |> Enum.take(6) |> Enum.map(& &1.id)

    assert {:ok, second} = summary(camera_page: 2)
    assert length(second["cameras"]) == 6
  end

  test "today is partial with future bins distinct and fixed cutoff consumers agree" do
    now = DateTime.add(@start, 3600)
    event(0)
    event(3600)
    assert {:ok, a} = Activity.daily_summary(@day, as_of: now)
    assert a["totals"]["crossings"] == 1
    assert Enum.count(a["bins"], & &1["observed"]) == 1
    assert {:ok, ^a} = Activity.daily_summary(Date.to_iso8601(LocalTime.date(now)), as_of: now)
  end

  test "malformed filters are rejected without atom conversion" do
    for day <- ["bad", [], %{}, "9999-12-31", nil],
        do: assert({:error, :invalid_filters} = Activity.daily_summary(day, as_of: @now))

    for camera <- [nil, [], %{}, "../secret"],
        do: assert({:error, :invalid_filters} = summary(camera_id: camera))

    for page <- [0, -1, 10_001, [], %{}, "bad"],
        do: assert({:error, :invalid_filters} = summary(camera_page: page))

    assert {:error, :invalid_filters} = Activity.daily_summary(@day, %{})
  end

  test "implicit selection rolls over at CST midnight while explicit day remains fixed" do
    alias Sentinel.Activity.Filters
    before = ~U[2026-11-20 05:59:59Z]
    after_midnight = ~U[2026-11-20 06:00:00Z]
    f = Filters.changeset(%{}, before) |> Ecto.Changeset.apply_changes()
    assert f.day == ~D[2026-11-19]
    assert Filters.rollover(f, %{}, after_midnight).day == ~D[2026-11-20]
    assert Filters.rollover(f, %{"day" => "2026-11-19"}, after_midnight).day == ~D[2026-11-19]
    assert Filters.rollover(nil, %{}, after_midnight) == nil
  end

  test "earlier snapshots are not labelled late and peak ties choose first hour" do
    event(3600)

    e =
      event(7200, %{
        snapshot_quality: "primary",
        snapshot_received_at: @start,
        snapshot_width: 10,
        snapshot_height: 10
      })

    assert {:ok, data} = summary()
    assert data["peak_hour"] == 1
    assert Enum.find(data["crossing_samples"], &(&1["event_id"] == e.id))["late"] == false
  end

  test "branch attribution follows effective revision for additional photos and crossings" do
    source = Sentinel.OperationalReportFixtures.operational_source(%{branch: "Original"})

    Repo.update_all(from(s in Sentinel.OperationalReports.Source, where: s.id == ^source.id),
      set: [from: @start, zone_revision: 1]
    )

    event(10, %{camera_id: source.camera_id})
    old = episode_fixture(%{camera_id: source.camera_id, started_at: DateTime.add(@start, 10)})
    camera = Repo.get!(Sentinel.Monitoring.Camera, source.camera_id)
    Repo.update!(Ecto.Changeset.change(camera, branch: "Nueva"))

    {:ok, newer} =
      Sentinel.OperationalReports.Catalog.synchronize(camera.id, DateTime.add(@start, 3600))

    Repo.update_all(from(s in Sentinel.OperationalReports.Source, where: s.id == ^newer.id),
      set: [zone_revision: 1]
    )

    image_fixture(old, %{captured_at: DateTime.add(@start, 3601)})
    event(3601, %{camera_id: source.camera_id})
    assert {:ok, first} = summary(branch_id: to_string(source.branch_id), camera_id: camera.id)
    assert first["totals"]["crossings"] == 1
    assert first["totals"]["captures"] == 1
    assert {:ok, second} = summary(branch_id: to_string(newer.branch_id), camera_id: camera.id)
    assert second["totals"]["captures"] == 1
    assert second["totals"]["crossings"] == 1

    assert {:error, :invalid_filters} =
             summary(branch_id: to_string(source.branch_id), camera_id: "unrelated")

    assert {:ok, compact} = summary(projection: :dashboard)
    assert compact["cameras"] == []
    assert compact["area_samples"] == []
    assert compact["crossing_samples"] == []
    assert compact["totals"]["captures"] == 2
  end

  test "activity detail preserves midnight, cutoff and event versus image clocks" do
    late =
      event(1, %{
        snapshot_received_at: DateTime.add(@start, 3601),
        snapshot_quality: "primary",
        snapshot_width: 10,
        snapshot_height: 10
      })

    event(7200)

    attrs = %{
      "from" => "2026-11-19",
      "until" => "2026-11-19",
      "scope" => "activity",
      "as_of" => "2026-11-19T08:00:00Z",
      "hour" => "0"
    }

    cs = Sentinel.VisitorCounting.Filters.changeset(attrs)
    assert cs.valid?
    filters = Ecto.Changeset.apply_changes(cs)
    assert [found] = VisitorCounting.list_events(Sentinel.VisitorCounting.Filters.query(filters))
    assert found.id == late.id

    image_filters =
      attrs
      |> Map.merge(%{"scope" => "images", "hour" => "1"})
      |> Sentinel.VisitorCounting.Filters.changeset()
      |> Ecto.Changeset.apply_changes()

    assert [found] =
             VisitorCounting.list_events(Sentinel.VisitorCounting.Filters.query(image_filters))

    assert found.id == late.id
    params = Sentinel.VisitorCounting.Filters.params(filters)
    assert params["scope"] == "activity"
    assert params["as_of"] == "2026-11-19T08:00:00.000000Z"
    refute Sentinel.VisitorCounting.Filters.changeset(Map.delete(attrs, "as_of")).valid?
  end
end
