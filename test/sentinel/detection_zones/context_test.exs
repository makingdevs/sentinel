defmodule Sentinel.DetectionZones.ContextTest do
  use Sentinel.DataCase, async: true
  import Sentinel.MonitoringFixtures
  alias Sentinel.DetectionZones
  alias Sentinel.Monitoring.Camera

  setup do
    camera_catalog_fixture()
    :ok
  end

  defp zone do
    %{
      "name" => "Acceso",
      "classes" => [0, 2],
      "confidence" => 0.6,
      "enabled" => true,
      "vertices" => [%{"x" => 0, "y" => 0}, %{"x" => 1, "y" => 0}, %{"x" => 0, "y" => 1}]
    }
  end

  defp camera_id, do: hd(Sentinel.Monitoring.list_cameras()).id

  test "save, stable server ID, isolation, empty set and broadcast after successful write" do
    id = camera_id()
    DetectionZones.subscribe(id)
    base = DetectionZones.get_zone_set(id)
    assert {:ok, saved} = DetectionZones.save_zone_set(id, base, %{"zones" => [zone()]})
    assert_receive {:zones_changed, ^id, revision}
    assert saved.revision == revision
    assert hd(saved.zones).id
    assert DetectionZones.get_zone_set(id).zones == saved.zones
    assert DetectionZones.get_zone_set("another").zones == []
    attrs = %{"zones" => [DetectionZones.zone_params(hd(saved.zones))]}
    assert {:ok, updated} = DetectionZones.save_zone_set(id, saved, attrs)
    assert hd(updated.zones).id == hd(saved.zones).id
    assert {:ok, empty} = DetectionZones.save_zone_set(id, updated, %{"zones" => []})
    assert empty.zones == []
  end

  test "stale initial and existing edits preserve saved version" do
    id = camera_id()
    base = DetectionZones.get_zone_set(id)
    assert {:ok, saved} = DetectionZones.save_zone_set(id, base, %{"zones" => [zone()]})
    assert {:error, conflict} = DetectionZones.save_zone_set(id, base, %{"zones" => []})
    assert conflict.errors[:revision]
    assert {:ok, _} = DetectionZones.save_zone_set(id, saved, %{"zones" => []})
    assert {:error, conflict} = DetectionZones.save_zone_set(id, saved, %{"zones" => [zone()]})
    assert conflict.errors[:revision]
  end

  test "invalid fields, foreign IDs and excessive payload are rejected without publication" do
    id = camera_id()
    base = DetectionZones.get_zone_set(id)
    DetectionZones.subscribe(id)

    for attrs <- [
          %{"camera_id" => "other", "zones" => []},
          %{"zones" => List.duplicate(zone(), 9)},
          %{"zones" => [Map.put(zone(), "id", Ecto.UUID.generate())]},
          %{"zones" => [Map.put(zone(), "classes", [1])]},
          %{"zones" => [Map.put(zone(), "confidence", 0.1)]},
          %{"zones" => [Map.put(zone(), "vertices", [%{"x" => 0, "y" => 0}])]}
        ] do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               DetectionZones.save_zone_set(id, base, attrs)
    end

    refute_received {:zones_changed, _, _}
  end

  test "archival keeps configuration but disables snapshots and writes" do
    id = camera_id()

    assert {:ok, saved} =
             DetectionZones.save_zone_set(id, DetectionZones.get_zone_set(id), %{
               "zones" => [zone()]
             })

    camera = Repo.get!(Camera, id)
    camera = Repo.update!(Ecto.Changeset.change(camera, archived_at: DateTime.utc_now()))
    assert DetectionZones.snapshot(id).zones == []
    assert {:error, :unknown_camera} = DetectionZones.save_zone_set(id, saved, %{"zones" => []})
    Repo.update!(Ecto.Changeset.change(camera, archived_at: nil))
    assert DetectionZones.snapshot(id).zones == saved.zones
  end
end
