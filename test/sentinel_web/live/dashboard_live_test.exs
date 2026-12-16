defmodule SentinelWeb.DashboardLiveTest do
  use SentinelWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Ecto.Query
  import Sentinel.AreaCaptureFixtures
  import Sentinel.OperationalReportFixtures
  alias Sentinel.{LocalTime, Repo, VisitorCounting}

  defp event(camera \\ "historic") do
    key = Ecto.UUID.generate()

    {:ok, event, :inserted} =
      VisitorCounting.create_event(%{
        camera_id: camera,
        crossed_at: LocalTime.midnight_utc(LocalTime.today()) |> Map.put(:microsecond, {0, 6}),
        direction: "entry",
        rule_revision: 1,
        tracking_session_id: "dashboard",
        track_id: 1,
        crossing_number: 1,
        confidence: 0.9,
        bbox: %{},
        snapshot_key: key,
        dedupe_key: key
      })

    event
  end

  test "initial placeholders become essential metrics and accessible 24-hour charts", %{
    conn: conn
  } do
    conn = get(conn, "/dashboard")

    assert conn
           |> html_response(200)
           |> LazyHTML.from_document()
           |> LazyHTML.query("#dashboard-skeleton")
           |> Enum.count() == 1

    {:ok, view, _} = live(conn)
    render_async(view, 5_000)
    refute has_element?(view, "#dashboard-error")
    assert has_element?(view, "#metric-crossings p", "0")
    assert has_element?(view, "#metric-captures p", "0")
    assert has_element?(view, "#dashboard-crossing-chart-table tbody tr:nth-child(24)")
    assert has_element?(view, "#dashboard-area-chart-table caption")
    assert has_element?(view, "#dashboard-retention")
    assert has_element?(view, "#operation-cutoff")
    assert has_element?(view, "#dashboard-today[href='/dashboard']")
  end

  test "area rhythm on Dashboard charts zone photos and links to its filtered history", %{
    conn: conn
  } do
    source = operational_source(%{branch: "Dashboard áreas"})
    zone_id = Ecto.UUID.generate()

    Repo.update_all(
      from(s in Sentinel.OperationalReports.Source, where: s.id == ^source.id),
      set: [zone_revision: 1]
    )

    day = LocalTime.today()

    captured_at =
      DateTime.add(LocalTime.midnight_utc(day), 8 * 3600)
      |> Map.put(:microsecond, {0, 6})

    episode_fixture(%{
      camera_id: source.camera_id,
      zone_id: zone_id,
      zone_name: "Entrada",
      zone_revision: 1,
      started_at: captured_at,
      last_seen_at: captured_at,
      ended_at: captured_at
    })

    {:ok, view, _} =
      live(conn, "/dashboard?branch_id=#{source.branch_id}&camera_id=#{source.camera_id}")

    render_async(view, 5_000)

    assert has_element?(view, "#dashboard-area-rhythm-chart[role='img']")
    assert has_element?(view, "#dashboard-area-rhythm-chart-legend-1", "Entrada · Banqueta")

    assert has_element?(
             view,
             "#dashboard-area-rhythm-series a[href*='/area-captures'][href*='hour=08'][href*='branch_id=#{source.branch_id}'][href*='camera_id=#{source.camera_id}'][href*='as_of=']"
           )
  end

  test "detail links preserve the day, cutoff and historical camera without loading galleries", %{
    conn: conn
  } do
    es = for _ <- 1..8, do: event()
    ep = episode_fixture()
    for _ <- 1..8, do: image_fixture(ep)
    {:ok, view, _} = live(conn, "/dashboard?camera_id=historic")
    render_async(view, 5_000)
    assert has_element?(view, "#metric-crossings p", "8")

    assert has_element?(
             view,
             "#dashboard-view-crossings[href*='scope=activity'][href*='as_of='][href*='camera_id=historic']"
           )

    assert has_element?(view, "#dashboard-view-captures[href*='scope=activity'][href*='as_of=']")
    refute has_element?(view, "#dashboard-camera-table")
    refute has_element?(view, "#dashboard-crossing-photos")
    refute has_element?(view, "#dashboard-area-photos")
    assert response(get(conn, "/visitors/events/#{List.last(es).id}/snapshot"), 404)
  end

  test "daily navigation and optional camera preserve URL context", %{conn: conn} do
    for n <- 1..21, do: event("camera-#{n}")
    {:ok, view, _} = live(conn, "/dashboard")
    render_async(view, 5_000)
    assert has_element?(view, "#dashboard-day-next[disabled]")
    view |> element("#dashboard-day-previous") |> render_click()
    assert_patch(view)
    render_async(view, 5_000)
    refute has_element?(view, "#dashboard-day-next[disabled]")
    view |> element("#dashboard-today") |> render_click()
    render_async(view, 5_000)

    view
    |> form("#dashboard-filters",
      filters: %{day: to_string(LocalTime.today()), camera_id: "camera-1"}
    )
    |> render_submit()

    render_async(view, 5_000)
    assert has_element?(view, "#metric-crossings p", "1")
    assert has_element?(view, "#dashboard-cutoff", "camera-1")
    view |> element("#dashboard-today") |> render_click()
    render_async(view, 5_000)
    assert_patch(view, "/dashboard")
    assert has_element?(view, "#metric-crossings p", "21")
    view |> form("#dashboard-filters", filters: %{day: "9999-12-31"}) |> render_submit()
    assert has_element?(view, "#dashboard-filters p", "elige una fecha")
  end

  test "HTTP and connected LiveView reject remote clients and home hides local navigation", %{
    conn: conn
  } do
    assert response(get(%{conn | remote_ip: {203, 0, 113, 1}}, "/dashboard"), 403)

    remote =
      put_private(conn, :live_view_connect_info, %{peer_data: %{address: {203, 0, 113, 1}}})

    assert {:error, {:redirect, %{to: "/cameras"}}} = live(remote, "/dashboard")
    local_home = conn |> get("/") |> html_response(200) |> LazyHTML.from_document()
    assert local_home |> LazyHTML.query("#home-dashboard") |> Enum.count() == 1

    remote_home =
      %{conn | remote_ip: {203, 0, 113, 1}}
      |> get("/")
      |> html_response(200)
      |> LazyHTML.from_document()

    assert remote_home |> LazyHTML.query("#home-dashboard") |> Enum.empty?()
  end

  test "persisted events and retention refresh history independently from operation", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/dashboard")
    render_async(view, 5_000)
    e = event()
    ep = episode_fixture()
    image_fixture(ep)
    Phoenix.PubSub.broadcast(Sentinel.PubSub, "visitor_events", {:passage_saved, e.id})
    send(view.pid, {:area_capture, :close, ep.id})
    send(view.pid, {:refresh, :activity})
    render_async(view, 5_000)
    assert has_element?(view, "#metric-crossings p", "1")
    assert has_element?(view, "#metric-captures p", "2")
    Repo.delete!(e)
    send(view.pid, :passages_pruned)
    send(view.pid, {:refresh, :activity})
    render_async(view, 5_000)
    assert has_element?(view, "#metric-crossings p", "0")
    assert has_element?(view, "#metric-captures p", "2")
    assert has_element?(view, "#operation-cutoff")
  end

  test "malformed URL does not load false zero data", %{conn: conn} do
    {:ok, view, _} = live(conn, "/dashboard?day=invalid&camera_page[]=1")
    render_async(view, 5_000)
    assert has_element?(view, "#dashboard-error")
    refute has_element?(view, "#dashboard-metrics")
    assert has_element?(view, "#operation-cutoff")
  end

  test "source settings and catalog changes refresh current operation safely", %{conn: conn} do
    {:ok, view, _} = live(conn, "/dashboard")
    render_async(view, 5_000)
    send(view.pid, {:camera_sources_changed, "unknown"})
    send(view.pid, {:rule_changed, "unknown"})
    send(view.pid, {:area_settings_changed, "unknown"})
    send(view.pid, {:visitor_status, "unknown", :error})
    send(view.pid, {:area_status, "unknown", :active})
    send(view.pid, {:camera_changed, "unknown"})
    send(view.pid, {:refresh, :operation})
    send(view.pid, {:refresh, :activity})
    render_async(view, 5_000)
    assert has_element?(view, "#operation-cutoff")
    refute has_element?(view, "#operation-error")
    refute has_element?(view, "#dashboard-error")
  end
end
