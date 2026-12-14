defmodule SentinelWeb.OperationsLiveTest do
  use SentinelWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Sentinel.OperationalReportFixtures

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
    assert has_element?(view, "#operations-cutoff", "2026-12-10")
    view |> element("#operations-week") |> render_click()
    assert_patch(view)
    render_async(view, 5_000)
    assert has_element?(view, "#operations-cutoff", Date.to_iso8601(Sentinel.LocalTime.today()))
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
end
