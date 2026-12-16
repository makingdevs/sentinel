defmodule Sentinel.OperationalReportsTest do
  use Sentinel.DataCase, async: true
  import Sentinel.OperationalReportFixtures
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.OperationalReports
  @now ~U[2026-12-12 18:00:00.000000Z]
  @day ~U[2026-12-10 14:00:00.000000Z]

  defp report(attrs \\ %{}) do
    OperationalReports.report(
      Map.merge(%{"from" => "2026-12-10", "until" => "2026-12-10"}, attrs),
      now: @now
    )
  end

  test "both directions count sidewalk, measurement boundaries exclude night and sources without events remain visible" do
    source = operational_source()
    empty = operational_source(%{branch: "Otra"})
    operational_event(source.camera_id, DateTime.add(@day, -1))
    operational_event(source.camera_id, @day)
    operational_event(source.camera_id, DateTime.add(@day, 3600), %{direction: "exit"})
    operational_event(source.camera_id, DateTime.add(@day, 13 * 3600))
    assert {:ok, data} = report(%{"granularity" => "hour"})
    assert data.summary.crossings == 2
    assert length(data.series) == 13
    assert Enum.sum(Enum.map(data.series, & &1.crossings)) == 2
    assert Enum.sum(Enum.map(data.branches, & &1.crossings)) == 2

    assert Enum.sum(for branch <- data.branch_series, row <- branch.series, do: row.crossings) ==
             2

    assert Enum.find(data.branch_series, &(&1.id == empty.branch_id)).series |> length() == 13
    assert Enum.find(data.cameras, &(&1.id == empty.camera_id)).crossings == 0
    assert data.summary.quality == "desconocida"
    assert data.entries == nil
    assert data.capture_index == nil
    assert data.ranking == []
    assert data.peak.key == "2026-12-10 08:00"
  end

  test "area evidence remains available without removed activity metrics" do
    source = operational_source()
    # Preserve the tested historical zone revision.
    Repo.update_all(from(s in Sentinel.OperationalReports.Source, where: s.id == ^source.id),
      set: [zone_revision: 1]
    )

    old =
      episode_fixture(%{
        camera_id: source.camera_id,
        started_at: DateTime.add(@day, -3600),
        last_seen_at: DateTime.add(@day, 7200),
        ended_at: DateTime.add(@day, 7200),
        counts: %{"0" => 1, "2" => 99}
      })

    image = image_fixture(old, %{captured_at: @day, counts: %{"0" => 3, "2" => 100}})
    assert {:ok, data} = report()
    assert [area] = data.areas
    assert area["image_id"] == "#{old.id}-#{image.id}"
    assert area["camera_id"] == source.camera_id

    csv = Sentinel.OperationalReports.CSV.encode(data)

    for metric <-
          ~w(started intersected initial_photos additional_photos people_observations max_people) do
      refute Map.has_key?(area, metric)
      refute csv =~ ~s("#{metric}")
    end
  end

  test "area rhythm combines initial and additional images by zone and operational hour" do
    source = operational_source()
    zone_a = Ecto.UUID.generate()
    zone_b = Ecto.UUID.generate()

    Repo.update_all(from(s in Sentinel.OperationalReports.Source, where: s.id == ^source.id),
      set: [zone_revision: 1]
    )

    current_episode =
      episode_fixture(%{
        camera_id: source.camera_id,
        zone_id: zone_a,
        zone_name: "Entrada",
        zone_revision: 1,
        started_at: @day,
        last_seen_at: DateTime.add(@day, 3600),
        ended_at: DateTime.add(@day, 3600)
      })

    image_fixture(current_episode, %{captured_at: DateTime.add(@day, 3600)})

    previous_episode =
      episode_fixture(%{
        camera_id: source.camera_id,
        zone_id: zone_b,
        zone_name: "Caja",
        zone_revision: 1,
        started_at: DateTime.add(@day, -3600),
        last_seen_at: DateTime.add(@day, 3600),
        ended_at: DateTime.add(@day, 3600)
      })

    image_fixture(previous_episode, %{captured_at: @day})

    assert {:ok, data} =
             report(%{
               "granularity" => "hour",
               "branch_id" => to_string(source.branch_id),
               "camera_id" => source.camera_id
             })

    assert [
             %{key: "2026-12-10 08:00", photos: 2, initial: 1, additional: 1},
             %{key: "2026-12-10 09:00", photos: 1, initial: 0, additional: 1}
           ] =
             data.area_rhythm.series

    assert Enum.map(data.area_rhythm.zones, & &1.zone_id) |> Enum.sort() ==
             Enum.sort([zone_a, zone_b])

    chart = SentinelWeb.OperationsChart.build_areas(data)
    assert chart.unit == "Fotos de áreas por hora"
    assert length(chart.branches) == 2

    csv = Sentinel.OperationalReports.CSV.encode(data)
    assert csv =~ ~s("area_rhythm")
    assert csv =~ ~s("photos",1,"fotos de áreas")
  end

  test "equivalent weekday comparison, zero base and partial cutoff remain explicit" do
    source = operational_source()
    operational_event(source.camera_id, ~U[2026-12-03 14:00:00.000000Z])
    operational_event(source.camera_id, @day)
    operational_event(source.camera_id, DateTime.add(@day, 3600))
    assert {:ok, data} = report()
    assert data.summary.difference == 1
    assert data.summary.variation == 100.0
    refute data.summary.eligible
    assert {:ok, partial} = report(%{"as_of" => "2026-12-10T15:00:00Z"})
    assert partial.summary.crossings == 1
    assert partial.summary.base == 1
    assert partial.summary.expected_seconds == partial.summary.base_expected_seconds
    assert {:ok, zero} = report(%{"from" => "2026-12-09", "until" => "2026-12-09"})
    assert zero.summary.variation == nil
  end

  test "source reassignment preserves certified historical branch attribution" do
    source = operational_source(%{branch: "Anterior"})
    operational_event(source.camera_id, @day)
    camera = Repo.get!(Sentinel.Monitoring.Camera, source.camera_id)
    Repo.update!(Ecto.Changeset.change(camera, branch: "Nueva"))

    {:ok, _} =
      Sentinel.OperationalReports.Catalog.synchronize(camera.id, DateTime.add(@day, 3600))

    operational_event(source.camera_id, DateTime.add(@day, 3601))
    assert {:ok, data} = report()
    assert Enum.find(data.branches, &(&1.label == "Anterior")).crossings == 1
    assert Enum.find(data.branches, &(&1.label == "Nueva")).crossings == 1

    assert {:ok, selected} =
             report(%{"branch_id" => to_string(source.branch_id), "camera_id" => camera.id})

    assert selected.summary.crossings == 1
    assert {:ok, historical} = report(%{"from" => "2026-12-09", "until" => "2026-12-09"})

    assert Enum.any?(
             historical.options.cameras,
             &(&1["id"] == camera.id and &1["branch_id"] == source.branch_id)
           )
  end

  test "drilldown filters preserve branch, daily schedule, hour and cutoff in both histories" do
    source = operational_source()
    operational_event(source.camera_id, DateTime.add(@day, -1))
    operational_event(source.camera_id, @day)
    operational_event(source.camera_id, DateTime.add(@day, 3600))

    attrs = %{
      "from" => "2026-12-10",
      "until" => "2026-12-10",
      "operational" => "true",
      "as_of" => "2026-12-11T06:00:00Z",
      "hour" => "8",
      "branch_id" => to_string(source.branch_id)
    }

    query =
      attrs
      |> Sentinel.VisitorCounting.Filters.changeset()
      |> Ecto.Changeset.apply_changes()
      |> Sentinel.VisitorCounting.Filters.query()

    assert length(Sentinel.VisitorCounting.list_events(query)) == 1

    ep =
      episode_fixture(%{
        camera_id: source.camera_id,
        started_at: @day,
        last_seen_at: DateTime.add(@day, 7200)
      })

    image_fixture(ep, %{captured_at: DateTime.add(@day, 3600)})

    Repo.update_all(from(s in Sentinel.OperationalReports.Source, where: s.id == ^source.id),
      set: [zone_revision: 1]
    )

    area_query =
      attrs
      |> Sentinel.AreaCaptures.Filters.changeset()
      |> Ecto.Changeset.apply_changes()
      |> Sentinel.AreaCaptures.Filters.query()

    assert Sentinel.AreaCaptures.count_images(area_query) == 1
    assert {:ok, %{total: 1}} = Sentinel.AreaCaptures.Timeline.activity(area_query)
  end

  test "bounded densities distinguish image and event clocks and include additional photos from older episodes" do
    source = operational_source()

    Repo.update_all(from(s in Sentinel.OperationalReports.Source, where: s.id == ^source.id),
      set: [zone_revision: 1]
    )

    operational_event(source.camera_id, @day, %{
      snapshot_received_at: DateTime.add(@day, 3601),
      snapshot_quality: "primary",
      snapshot_width: 10,
      snapshot_height: 10
    })

    old =
      episode_fixture(%{
        camera_id: source.camera_id,
        started_at: DateTime.add(@day, -3600),
        last_seen_at: @day
      })

    image_fixture(old, %{captured_at: DateTime.add(@day, 3601)})
    assert {:ok, data} = report()
    assert length(data.image_density) == 288
    assert length(data.hourly_analysis) == 24
    assert Enum.sum(Enum.map(data.image_density, & &1["count"])) == 1
    assert Enum.sum(Enum.map(data.area_density, & &1["count"])) == 1
    assert Enum.at(data.hourly_analysis, 8)["crossings"] == 1
    assert Enum.at(data.hourly_analysis, 9)["additional"] == 1
    refute Enum.at(data.hourly_analysis, 7)["in_scope"]
    assert {:ok, cut} = report(%{"as_of" => "2026-12-10T15:00:00Z"})
    assert cut.summary.crossings == 1
    assert Enum.sum(Enum.map(cut.image_density, & &1["count"])) == 0
    assert Enum.sum(Enum.map(cut.area_density, & &1["count"])) == 0
    assert {:ok, range} = report(%{"from" => "2026-09-11", "until" => "2026-12-12"})
    assert length(range.image_density) <= 288
    assert length(range.area_density) <= 288
  end
end
