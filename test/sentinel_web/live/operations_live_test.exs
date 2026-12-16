defmodule SentinelWeb.OperationsLiveTest do
  use SentinelWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Ecto.Query
  import Sentinel.OperationalReportFixtures
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.Repo

  test "async screen, branch/source filters and CSV share the report cutoff", %{conn: conn} do
    source = operational_source(%{branch: "Prueba operaciones"})
    operational_event(source.camera_id, ~U[2026-12-10 14:00:00.000000Z])
    {:ok, view, _} = live(conn, "/reports/operations?from=2026-12-10&until=2026-12-10")
    render_async(view, 5_000)
    assert has_element?(view, "#operations-filters")
    assert has_element?(view, "#operations-crossings", "1")
    assert has_element?(view, "#operations-unavailable", "No disponibles")
    assert has_element?(view, "#operations-chart[role='img']")
    assert has_element?(view, "#operations-series-table caption")
    assert has_element?(view, "#operations-branches tr")
    assert has_element?(view, "#operations-export[href*='as_of=']")
    assert has_element?(view, "#operations-ranking-empty")

    view
    |> form("#operations-filters",
      report: %{
        branch_id: to_string(source.branch_id),
        from: "2026-12-10",
        until: "2026-12-10",
        granularity: "hour"
      }
    )
    |> render_submit()

    assert_patch(view)
    render_async(view, 5_000)
    assert has_element?(view, "#operations-series tr:nth-child(13)")
    refute has_element?(view, "#operations-stale")
  end

  test "area rhythm charts photos by zone and its detail link keeps the report selection", %{
    conn: conn
  } do
    source = operational_source(%{branch: "Ritmo áreas"})
    zone_id = Ecto.UUID.generate()

    Repo.update_all(
      from(s in Sentinel.OperationalReports.Source, where: s.id == ^source.id),
      set: [zone_revision: 1]
    )

    episode =
      episode_fixture(%{
        camera_id: source.camera_id,
        zone_id: zone_id,
        zone_name: "Entrada",
        zone_revision: 1,
        started_at: ~U[2026-12-10 14:00:00.000000Z],
        last_seen_at: ~U[2026-12-10 15:00:00.000000Z],
        ended_at: ~U[2026-12-10 15:00:00.000000Z]
      })

    image_fixture(episode, %{captured_at: ~U[2026-12-10 15:00:00.000000Z]})

    query =
      URI.encode_query(%{
        from: "2026-12-10",
        until: "2026-12-10",
        branch_id: source.branch_id,
        camera_id: source.camera_id,
        zone_id: zone_id,
        granularity: "hour",
        as_of: "2026-12-11T06:00:00Z"
      })

    {:ok, view, _} = live(conn, "/reports/operations?" <> query)
    render_async(view, 5_000)

    assert has_element?(view, "#operations-area-rhythm-chart[role='img']")
    assert has_element?(view, "#operations-area-rhythm-chart-legend-1", "Entrada · Banqueta")

    assert has_element?(
             view,
             "#operations-area-rhythm-chart-interval-0[aria-label*='Total: 1 fotos']"
           )

    assert has_element?(
             view,
             "#operations-area-rhythm-chart-interval-1[aria-label*='Total: 1 fotos']"
           )

    assert has_element?(
             view,
             "#operations-area-rhythm-series a[href*='hour=08'][href*='branch_id=#{source.branch_id}'][href*='camera_id=#{source.camera_id}'][href*='zone_id=#{zone_id}'][href*='as_of=']"
           )
  end

  test "invalid selection preserves previous result with an explicit stale marker", %{conn: conn} do
    {:ok, view, _} = live(conn, "/reports/operations")
    render_async(view, 5_000)
    render_patch(view, "/reports/operations?from=invalid")
    assert has_element?(view, "#operations-error")
    assert has_element?(view, "#operations-stale")
    refute has_element?(view, "#operations-export")
    render_patch(view, "/reports/operations")
    render_async(view, 5_000)
    refute has_element?(view, "#operations-error")
  end

  test "CSV is formula safe, bounded and restricted to loopback", %{conn: conn} do
    source = operational_source(%{branch: "=SUM(1,2)"})
    operational_event(source.camera_id, ~U[2026-12-10 14:00:00.000000Z])
    path = "/reports/operations.csv?from=2026-12-10&until=2026-12-10&as_of=2026-12-11T06:00:00Z"
    response = get(conn, path)
    csv = response(response, 200)
    assert csv =~ "'=SUM(1,2)"
    assert csv =~ "2026-12-11T06:00:00"

    {:ok, report} =
      Sentinel.OperationalReports.report(%{
        "from" => "2026-12-10",
        "until" => "2026-12-10",
        "as_of" => "2026-12-11T06:00:00Z"
      })

    assert csv == Sentinel.OperationalReports.CSV.encode(report)
    assert csv =~ ~s("summary","all","crossings",#{report.summary.crossings},)
    assert csv =~ ~s("comparison")
    assert get_resp_header(response, "cache-control") == ["no-store"]
    assert get(conn, "/reports/operations.csv?from=bad").status == 422
    assert get(%{conn | remote_ip: {10, 0, 0, 1}}, path).status == 403
    assert get(%{conn | remote_ip: {10, 0, 0, 1}}, "/reports/operations").status == 403
  end

  test "connected sockets reject remote peers", %{conn: conn} do
    remote =
      put_private(conn, :live_view_connect_info, %{peer_data: %{address: {203, 0, 113, 1}}})

    assert {:error, {:redirect, %{to: "/cameras"}}} = live(remote, "/reports/operations")
  end

  test "editing either history form preserves the report's cutoff and branch", %{conn: conn} do
    source = operational_source()

    query =
      URI.encode_query(%{
        from: "2026-12-10",
        until: "2026-12-10",
        operational: true,
        as_of: "2026-12-11T06:00:00Z",
        branch_id: source.branch_id
      })

    for {path, selector} <- [
          {"/area-captures", "#area-capture-filters"},
          {"/visitors", "#visitor-filters"}
        ] do
      {:ok, view, _} = live(conn, path <> "?" <> query)
      render_async(view, 5_000)

      view
      |> form(selector, filters: %{from: "2026-12-09", until: "2026-12-10"})
      |> render_submit()

      patched = assert_patch(view)
      params = patched |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
      assert params["operational"] == "true"
      assert params["branch_id"] == to_string(source.branch_id)
      assert String.starts_with?(params["as_of"], "2026-12-11T06:00:00")
      render_async(view, 5_000)
    end
  end

  test "latest filter request wins and weekly and monthly selections remain shareable", %{
    conn: conn
  } do
    source = operational_source()
    operational_event(source.camera_id, ~U[2026-12-10 14:00:00.000000Z])
    {:ok, view, _} = live(conn, "/reports/operations?from=2026-12-10&until=2026-12-10")
    render_patch(view, "/reports/operations?from=2026-12-09&until=2026-12-09")
    render_patch(view, "/reports/operations?from=2026-12-10&until=2026-12-10")
    render_async(view, 5_000)
    # Drain the coalesced final query after the first in-flight result.
    render_async(view, 5_000)
    assert has_element?(view, "#operations-crossings", "1")
    assert has_element?(view, "#operations-cutoff", "jueves 10 diciembre 2026")
    view |> element("#operations-week") |> render_click()
    assert_patch(view)
    render_async(view, 5_000)

    assert has_element?(
             view,
             "#operations-cutoff",
             Sentinel.LocalTime.display_date(Sentinel.LocalTime.today())
           )

    view |> element("#operations-month") |> render_click()
    assert_patch(view)
    render_async(view, 5_000)
    refute has_element?(view, "#operations-error")
  end

  test "weekly heatmap has all weekday/hour cells and observed flow", %{conn: conn} do
    source = operational_source()
    operational_event(source.camera_id, ~U[2026-12-01 14:00:00.000000Z])
    {:ok, view, _} = live(conn, "/reports/operations?from=2026-12-01&until=2026-12-07")
    render_async(view, 5_000)
    assert has_element?(view, "#heatmap-2-8", "1 cruces")
    assert has_element?(view, "#heatmap-7-20")
    assert has_element?(view, "#operations-heatmap-legend")
    assert has_element?(view, "#heatmap-2-8[tabindex='0'][title*='1 cruces']")
    assert has_element?(view, "#operations-heatmap-details-toggle")
    refute has_element?(view, "#operations-heatmap-details[open]")
    assert has_element?(view, "#operations-heatmap-details-table caption")
    assert has_element?(view, "#heatmap_details-2-8", "Martes")
    refute has_element?(view, "#operations-heatmap-empty")
  end

  test "monthly activity shows daily counts and keeps report filters when opening a day", %{
    conn: conn
  } do
    source = operational_source(%{branch: "Calendario mensual"})
    operational_event(source.camera_id, ~U[2026-12-10 14:00:00.000000Z])

    query =
      URI.encode_query(%{
        from: "2026-12-01",
        until: "2026-12-14",
        branch_id: source.branch_id,
        camera_id: source.camera_id,
        as_of: "2026-12-14T22:00:00Z"
      })

    {:ok, view, _} = live(conn, "/reports/operations?" <> query)
    render_async(view, 5_000)

    assert has_element?(view, "#operations-monthly-activity h2", "Actividad mensual")
    assert has_element?(view, "#monthly_activity-operations-month-2026-12", "diciembre 2026")

    assert has_element?(
             view,
             "#operations-monthly-activity-day-2026-12-10[href*='granularity=hour'][href*='branch_id=#{source.branch_id}'][href*='camera_id=#{source.camera_id}'][href*='as_of=']",
             "1"
           )

    view |> element("#operations-monthly-activity-day-2026-12-10") |> render_click()
    params = assert_patch(view) |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert params["from"] == "2026-12-10"
    assert params["until"] == "2026-12-10"
    assert params["granularity"] == "hour"
    assert params["branch_id"] == to_string(source.branch_id)
    assert params["camera_id"] == source.camera_id
    assert params["as_of"] == "2026-12-14T22:00:00.000000Z"
  end

  test "sidewalk chart identifies axes, branch counts and switches to hourly detail", %{
    conn: conn
  } do
    first = operational_source(%{branch: "Centro"})
    second = operational_source(%{branch: "Norte"})
    operational_event(first.camera_id, ~U[2026-12-10 14:00:00.000000Z])
    operational_event(second.camera_id, ~U[2026-12-10 15:00:00.000000Z])
    operational_event(second.camera_id, ~U[2026-12-10 15:30:00.000000Z])
    {:ok, view, _} = live(conn, "/reports/operations?from=2026-12-10&until=2026-12-10")
    render_async(view, 5_000)
    assert has_element?(view, "#operations-chart-y-label", "Cruces por día")
    assert has_element?(view, "#operations-chart-x-label", "Fecha · CST")
    assert has_element?(view, "#operations-chart-legend-#{first.branch_id}", "Centro")
    assert has_element?(view, "#operations-chart-legend-#{second.branch_id}", "2 cruces")
    assert has_element?(view, "#operations-chart-branch-#{second.branch_id} polyline")

    assert has_element?(
             view,
             "#operations-chart-interval-0[aria-label*='Total: 3 cruces'][aria-label*='Norte: 2 cruces']"
           )

    assert has_element?(view, "#operations-single-point")
    view |> element("#operations-chart-hour") |> render_click()
    assert_patch(view)
    render_async(view, 5_000)
    assert has_element?(view, "#operations-chart-y-label", "Cruces por hora")
    assert has_element?(view, "#operations-chart-hour[aria-current='true']")

    assert has_element?(
             view,
             "#operations-chart-interval-1[aria-label*='09:00'][aria-label*='Total: 2 cruces']"
           )

    assert has_element?(view, "#operations-series tr:nth-child(13)")
    refute has_element?(view, "#operations-single-point")
  end

  test "month-to-date URL, previous complete month and day exploration show all six visuals", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/reports/operations")
    render_async(view, 5_000)
    today = Sentinel.LocalTime.today()

    assert has_element?(
             view,
             "#report_from[value='#{Date.to_iso8601(Date.beginning_of_month(today))}']"
           )

    assert has_element?(view, "#report_until[value='#{Date.to_iso8601(today)}']")

    assert has_element?(
             view,
             "#operations-export[href*='from=#{Date.to_iso8601(Date.beginning_of_month(today))}']"
           )

    for id <-
          ~w(operations-timeline operations-weekly-chart operations-image-density operations-area-density operations-crossing-hourly operations-area-hourly) do
      assert has_element?(view, "##{id}")
    end

    assert has_element?(view, "#operations-month-next[disabled]")
    view |> element("#operations-month-previous") |> render_click()
    params = assert_patch(view) |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    previous = today |> Date.beginning_of_month() |> Date.add(-1)
    assert params["from"] == Date.to_iso8601(Date.beginning_of_month(previous))
    assert params["until"] == Date.to_iso8601(previous)
    render_async(view, 5_000)
    view |> form("#operations-day-form", day: "2026-12-10") |> render_submit()
    params = assert_patch(view) |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert params["from"] == params["until"]
    assert params["granularity"] == "hour"
    render_async(view, 5_000)
    assert has_element?(view, "#operations-image-density h2", "jueves 10 diciembre 2026")

    assert has_element?(
             view,
             "#operations-image-density-bin-0[href*='scope=images'][href*='interval_from='][href*='as_of=']"
           )

    assert has_element?(view, "#operations-area-density-bin-0[href*='operational=true']")
  end
end
