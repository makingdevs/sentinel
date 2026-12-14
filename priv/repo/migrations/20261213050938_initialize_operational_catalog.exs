defmodule Sentinel.Repo.Migrations.InitializeOperationalCatalog do
  use Ecto.Migration

  def up do
    execute """
    INSERT INTO operational_branches(name, inserted_at, updated_at)
    SELECT DISTINCT branch, timezone('UTC', now()), timezone('UTC', now()) FROM cameras
    ON CONFLICT (name) DO NOTHING
    """

    execute """
    INSERT INTO operational_sources(camera_id, branch_id, label, crossings, areas,
      rule_revision, zone_revision, "from", inserted_at, updated_at)
    SELECT c.id, b.id, c.label,
      c.archived_at IS NULL AND coalesce(r.enabled, false),
      c.archived_at IS NULL AND coalesce(z.capture_enabled, false),
      coalesce(r.revision, 0), coalesce(z.revision, 0),
      timezone('UTC', now()), timezone('UTC', now()), timezone('UTC', now())
    FROM cameras c JOIN operational_branches b ON b.name=c.branch
    LEFT JOIN visitor_counting_rules r ON r.camera_id=c.id
    LEFT JOIN detection_zone_sets z ON z.camera_id=c.id
    ON CONFLICT DO NOTHING
    """
  end

  # Source revisions are evidence. Rolling back initialization must not erase it.
  def down, do: :ok
end
