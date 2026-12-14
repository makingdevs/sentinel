defmodule Sentinel.OperationalReportFixtures do
  @moduledoc false
  alias Sentinel.{Repo, VisitorCounting}
  alias Sentinel.OperationalReports.Catalog

  def operational_source(attrs \\ %{}) do
    attrs = Map.merge(%{id: Ecto.UUID.generate(), branch: "Sucursal", label: "Banqueta"}, attrs)
    camera = Repo.insert!(struct!(Sentinel.Monitoring.Camera, attrs))
    Repo.insert!(%Sentinel.VisitorCounting.Rule{camera_id: camera.id, enabled: true})
    {:ok, source} = Catalog.synchronize(camera.id, ~U[2026-01-01 00:00:00.000000Z])
    source
  end

  def operational_event(camera_id, at, attrs \\ %{}) do
    key = Ecto.UUID.generate()

    {:ok, event, _} =
      VisitorCounting.create_event(
        Map.merge(
          %{
            camera_id: camera_id,
            rule_revision: 1,
            crossed_at: at,
            direction: "entry",
            tracking_session_id: "operations",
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

    event
  end
end
