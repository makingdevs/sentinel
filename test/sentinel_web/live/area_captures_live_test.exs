defmodule SentinelWeb.AreaCapturesLiveTest do
  use SentinelWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Sentinel.AreaCaptureFixtures

  test "history and detail use stored zone metadata without any current zone", %{conn: conn} do
    e = episode_fixture(%{zone_name: "Área histórica eliminada"})
    {:ok, view, _} = live(conn, "/area-captures")
    render_async(view, 5_000)
    assert has_element?(view, "#area-open-#{e.id}", "Área histórica eliminada")
    assert has_element?(view, "#desktop-navigation-visitors[href='/visitors']")
    view |> element("#area-open-#{e.id}") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-detail h2", "Área histórica eliminada")
    assert has_element?(view, "#area-detail-metadata", "Abierto")

    assert has_element?(
             view,
             "#area-detail-image-#{e.id} img[src='/area-captures/#{e.id}/snapshot']"
           )

    view |> element("#area-close-detail") |> render_click()
    render_async(view, 5_000)
    refute has_element?(view, "#area-detail")
    assert has_element?(view, "#area-open-#{e.id}")
  end

  test "multiple images share an episode but keep individual times, counts and detail", %{
    conn: conn
  } do
    at =
      Sentinel.LocalTime.midnight_utc(Sentinel.LocalTime.today()) |> Map.put(:microsecond, {0, 6})

    episode = episode_fixture(%{started_at: at, last_seen_at: DateTime.add(at, 600)})
    image = image_fixture(episode, %{captured_at: DateTime.add(at, 600), counts: %{"0" => 2}})
    id = "#{episode.id}-#{image.id}"
    {:ok, view, _} = live(conn, "/area-captures")
    render_async(view, 5_000)
    assert has_element?(view, "#area-total", "2 capturas")
    assert has_element?(view, "#area-open-#{episode.id}")
    assert has_element?(view, "#area-open-#{id}")
    assert has_element?(view, "#area-timeline-summary", "2 capturas")
    view |> element("#area-bin-2") |> render_click()
    render_async(view, 5_000)
    refute has_element?(view, "#area-open-#{episode.id}")
    assert has_element?(view, "#area-open-#{id}")
    view |> element("#area-open-#{id}") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-detail-metadata", "Inicio del episodio #{episode.id}")
    assert has_element?(view, "#area-detail-metadata", "Personas: 2")
    assert has_element?(view, "#area-detail-image-#{id} img[src='/area-captures/#{id}/snapshot']")
  end

  test "pagination and historical filters remain in URL", %{conn: conn} do
    first = episode_fixture()
    for _ <- 1..24, do: episode_fixture()
    {:ok, view, _} = live(conn, "/area-captures")
    render_async(view, 5_000)
    assert has_element?(view, "#area-next")
    view |> element("#area-next") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-previous")
    assert has_element?(view, "#area-open-#{first.id}")
    view |> form("#area-capture-filters", filters: %{zone_id: first.zone_id}) |> render_submit()
    render_async(view, 5_000)

    assert_patch(
      view,
      "/area-captures?camera_id=&from=#{Sentinel.LocalTime.today()}&until=#{Sentinel.LocalTime.today()}&zone_id=#{first.zone_id}"
    )

    refute has_element?(view, "#area-next")
    assert has_element?(view, "#area-open-#{first.id}")
  end

  test "invalid URL, missing detail and invalid date range are safe", %{conn: conn} do
    {:ok, view, _} = live(conn, "/area-captures?zone_id=bad&from=invalid")
    assert has_element?(view, "#area-empty")
    send(view.pid, {:area_capture, :open, 1})
    send(view.pid, :refresh)
    render_async(view, 5_000)
    assert has_element?(view, "#area-empty")
    {:ok, view, _} = live(conn, "/area-captures/999999999999999999999999")
    render_async(view, 5_000)
    assert has_element?(view, "#area-detail-missing")
    today = Sentinel.LocalTime.today()

    view
    |> form("#area-capture-filters", filters: %{from: Date.add(today, 1), until: today})
    |> render_submit()

    assert has_element?(view, "#area-capture-filters p", "debe ser posterior")
  end

  test "HTTP and connected socket reject nonlocal clients", %{conn: conn} do
    assert response(get(%{conn | remote_ip: {203, 0, 113, 1}}, "/area-captures"), 403)
    conn = put_private(conn, :live_view_connect_info, %{peer_data: %{address: {203, 0, 113, 1}}})
    assert {:error, {:redirect, %{to: "/cameras"}}} = live(conn, "/area-captures")
  end

  test "PubSub refresh preserves filter and selected detail", %{conn: conn} do
    e = episode_fixture()
    {:ok, view, _} = live(conn, "/area-captures/#{e.id}?zone_id=#{e.zone_id}")
    render_async(view, 5_000)
    {:ok, _} = Sentinel.AreaCaptures.close(e, DateTime.utc_now())
    send(view.pid, {:area_capture, :close, e.id})
    send(view.pid, :refresh)
    render_async(view, 5_000)
    assert has_element?(view, "#area-detail-metadata", "Fin")
    refute has_element?(view, "#area-detail-metadata", "Abierto")
    assert has_element?(view, "#area-open-#{e.id}")
  end

  test "timeline selects an interval and preserves it through pagination and detail", %{
    conn: conn
  } do
    start =
      Sentinel.LocalTime.midnight_utc(Sentinel.LocalTime.today())
      |> DateTime.add(12 * 3600)
      |> Map.put(:microsecond, {0, 6})

    zone = Ecto.UUID.generate()

    first =
      episode_fixture(%{started_at: start, last_seen_at: start, ended_at: start, zone_id: zone})

    for n <- 1..24 do
      at = DateTime.add(start, n)
      episode_fixture(%{started_at: at, last_seen_at: at, ended_at: at, zone_id: zone})
    end

    other =
      episode_fixture(%{
        started_at: DateTime.add(start, 600),
        last_seen_at: DateTime.add(start, 600)
      })

    {:ok, view, _} = live(conn, "/area-captures")
    render_async(view, 5_000)
    assert has_element?(view, "#area-timeline-summary", "26 capturas")
    assert has_element?(view, "#area-bin-144[aria-label*='25 capturas']")
    view |> element("#area-bin-144") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-bin-144[aria-pressed=true]")
    assert has_element?(view, "#area-total", "25 capturas")
    refute has_element?(view, "#area-open-#{other.id}")
    view |> element("#area-next") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-open-#{first.id}")
    view |> element("#area-open-#{first.id}") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-detail")
    view |> element("#area-close-detail") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-total", "página 2")
    assert has_element?(view, "#area-bin-144[aria-pressed=true]")
    view |> element("#area-reset-selection") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-total", "26 capturas")
    refute has_element?(view, "#area-selected-interval")
  end

  test "chart respects historical area filter and camera color, and refresh keeps the selected interval",
       %{conn: conn} do
    {:ok, _} =
      Sentinel.Monitoring.save_camera(%{
        id: "chart-camera",
        branch: "Sucursal",
        label: "Entrada",
        color: "rose"
      })

    start =
      Sentinel.LocalTime.midnight_utc(Sentinel.LocalTime.today())
      |> DateTime.add(3600)
      |> Map.put(:microsecond, {0, 6})

    e = episode_fixture(%{camera_id: "chart-camera", started_at: start, last_seen_at: start})
    other = episode_fixture(%{started_at: start, last_seen_at: start})
    {:ok, view, _} = live(conn, "/area-captures?zone_id=#{e.zone_id}&bin=12")
    render_async(view, 5_000)
    assert has_element?(view, "#area-timeline-summary", "1 captura")
    assert has_element?(view, "#area-timeline-legend", "Sucursal · Entrada")
    assert has_element?(view, "#area-bin-12 span[style*='#fb7185']")
    refute has_element?(view, "#area-open-#{other.id}")
    send(view.pid, {:area_capture, :close, e.id})
    send(view.pid, :refresh)
    render_async(view, 5_000)
    assert has_element?(view, "#area-bin-12[aria-pressed=true]")
    assert has_element?(view, "#area-open-#{e.id}")
  end

  test "malformed chart selection falls back safely and invalid filters clear the chart", %{
    conn: conn
  } do
    e = episode_fixture()

    for selection <- ["bin=oops", "bin=999999999999999999999", "bin[]=2"] do
      {:ok, view, _} = live(conn, "/area-captures?#{selection}")
      render_async(view, 5_000)
      assert has_element?(view, "#area-selection-notice")
      assert has_element?(view, "#area-open-#{e.id}")
    end

    {:ok, view, _} = live(conn, "/area-captures?from=invalid")
    refute has_element?(view, "#area-timeline")
  end
end
