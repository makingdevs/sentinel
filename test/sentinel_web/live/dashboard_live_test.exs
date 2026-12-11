defmodule SentinelWeb.DashboardLiveTest do
  use SentinelWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Sentinel.AreaCaptureFixtures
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

  test "initial placeholders become six zero KPIs and accessible 24-hour charts", %{conn: conn} do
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

  test "photos remain bounded and use existing private routes with distinct typed IDs", %{
    conn: conn
  } do
    es = for _ <- 1..8, do: event()
    ep = episode_fixture()
    images = for _ <- 1..8, do: image_fixture(ep)
    {:ok, view, _} = live(conn, "/dashboard")
    render_async(view, 5_000)
    e = List.last(es)
    image = List.last(images)
    assert has_element?(view, "#metric-crossings p", "8")
    assert has_element?(view, "#metric-captures p", "9")
    assert has_element?(view, "#open-crossing-#{e.id}[href='/visitors/events/#{e.id}']")

    assert has_element?(
             view,
             "#snapshot-area-#{ep.id}-#{image.id} img[src='/area-captures/#{ep.id}-#{image.id}/snapshot'][loading='lazy']"
           )

    refute has_element?(view, "#open-crossing-#{hd(es).id}")
    refute has_element?(view, "#open-area-#{ep.id}-0")
    assert has_element?(view, "#dashboard-crossings[href*='mode=range']")
    # Missing files are ordinary 404s; persisted metrics remain available.
    assert response(get(conn, "/visitors/events/#{e.id}/snapshot"), 404)
    assert has_element?(view, "#metric-crossings p", "8")
  end

  test "filters, paging and return to today preserve URL context", %{conn: conn} do
    for n <- 1..21, do: event("camera-#{n}")
    {:ok, view, _} = live(conn, "/dashboard")
    render_async(view, 5_000)
    assert has_element?(view, "#dashboard-next")
    view |> element("#dashboard-next") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#dashboard-previous")
    refute has_element?(view, "#dashboard-next")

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
