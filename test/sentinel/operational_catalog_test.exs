defmodule Sentinel.OperationalCatalogTest do
  use Sentinel.DataCase, async: true
  alias Sentinel.OperationalReports.{Catalog, Source, Filters}
  alias Sentinel.Monitoring.Camera

  test "source revisions retain stable branch identity and do not invent past assignments" do
    camera = Repo.insert!(%Camera{id: Ecto.UUID.generate(), branch: "Norte", label: "Banqueta"})
    first_at = ~U[2026-11-01 14:00:00.000000Z]
    {:ok, first} = Catalog.synchronize(camera.id, first_at)
    {:ok, same} = Catalog.synchronize(camera.id, DateTime.add(first_at, 1))
    assert first.id == same.id
    assert first.from == first_at
    camera |> Ecto.Changeset.change(branch: "Sur") |> Repo.update!()
    {:ok, second} = Catalog.synchronize(camera.id, DateTime.add(first_at, 3600))
    assert second.branch_id != first.branch_id
    assert Repo.get!(Source, first.id).until == second.from
    assert second.opening_hour == 8
    assert second.closing_hour == 21
    assert {:ok, :ok} = Sentinel.Monitoring.archive_camera(camera.id)
  end

  test "filters reject malformed selections, future cuts and unbounded ranges" do
    now = ~U[2026-12-12 18:00:00.000000Z]

    for attrs <- [
          %{"camera_id" => nil},
          %{"branch_id" => "bad"},
          %{"from" => "2026-01-01"},
          %{"granularity" => "week"},
          %{"as_of" => "2027-01-01T00:00:00Z"}
        ] do
      refute Filters.changeset(attrs, now).valid?
    end

    cs = Filters.changeset(%{"from" => "2026-12-01", "until" => "2026-12-12"}, now)
    assert cs.valid?
    f = Ecto.Changeset.apply_changes(cs)
    windows = Filters.windows(f)
    assert windows.shift_days == 14

    assert DateTime.diff(windows.until, windows.from) ==
             DateTime.diff(windows.base_until, windows.base_from)

    assert Filters.params(f)["as_of"] == DateTime.to_iso8601(now)
  end
end
