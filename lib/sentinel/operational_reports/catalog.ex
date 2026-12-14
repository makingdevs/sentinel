defmodule Sentinel.OperationalReports.Catalog do
  @moduledoc "Effective source revisions; initial synchronization certifies only the future."
  import Ecto.Query
  alias Sentinel.{Monitoring, Repo}
  alias Sentinel.OperationalReports.{Branch, Source}

  def synchronize(camera_id, at \\ DateTime.utc_now()) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "operations:#{camera_id}"
      ])

      case Monitoring.get_camera(camera_id) do
        nil -> {:ok, nil}
        camera -> synchronize_camera(camera, at)
      end
    end)
  end

  def synchronize_all do
    for camera <- Monitoring.list_cameras(include_archived: true) do
      {:ok, _} = synchronize(camera.id)
    end

    :ok
  end

  defp synchronize_camera(camera, at) do
    rule = Sentinel.VisitorCounting.get_rule(camera.id)
    zones = Sentinel.DetectionZones.get_zone_set(camera.id)
    branch = find_branch(camera.branch)
    active? = is_nil(camera.archived_at)

    attrs = %{
      camera_id: camera.id,
      branch_id: branch.id,
      label: camera.label,
      crossings: active? and not is_nil(rule) and rule.enabled,
      areas: active? and zones.capture_enabled,
      rule_revision: if(rule, do: rule.revision, else: 0),
      zone_revision: zones.revision
    }

    current = Repo.one(from s in Source, where: s.camera_id == ^camera.id and is_nil(s.until))

    if current && Map.take(Map.from_struct(current), Map.keys(attrs)) == attrs do
      {:ok, current}
    else
      if current, do: current |> Source.changeset(%{until: at}) |> Repo.update!()
      %Source{} |> Source.changeset(Map.put(attrs, :from, at)) |> Repo.insert()
    end
  end

  defp find_branch(name) do
    %Branch{}
    |> Branch.changeset(%{name: name})
    |> Repo.insert!(on_conflict: :nothing, conflict_target: :name)

    Repo.get_by!(Branch, name: name)
  end

  def options do
    %{
      branches: Repo.all(from b in Branch, order_by: b.name, select: {b.name, b.id}),
      cameras:
        Repo.all(
          from s in Source,
            where: is_nil(s.until),
            order_by: s.label,
            select: %{id: s.camera_id, label: s.label, branch_id: s.branch_id}
        )
    }
  end
end
