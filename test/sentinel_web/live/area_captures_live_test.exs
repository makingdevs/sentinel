defmodule SentinelWeb.AreaCapturesLiveTest do
  use SentinelWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Sentinel.AreaCaptureFixtures

  test "history and detail use stored zone metadata without any current zone", %{conn: conn} do
    e = episode_fixture(%{zone_name: "Área histórica eliminada"})
    {:ok, view, _} = live(conn, "/area-captures")
    render_async(view, 1_000)
    assert has_element?(view, "#area-open-#{e.id}", "Área histórica eliminada")
    assert has_element?(view, "#area-crossings[href='/visitors']")
    view |> element("#area-open-#{e.id}") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#area-detail h2", "Área histórica eliminada")
    assert has_element?(view, "#area-detail-metadata", "Abierto")

    assert has_element?(
             view,
             "#area-detail-image-#{e.id} img[src='/area-captures/#{e.id}/snapshot']"
           )

    view |> element("#area-close-detail") |> render_click()
    render_async(view, 1_000)
    refute has_element?(view, "#area-detail")
    assert has_element?(view, "#area-open-#{e.id}")
  end

  test "pagination and historical filters remain in URL", %{conn: conn} do
    first = episode_fixture()
    for _ <- 1..24, do: episode_fixture()
    {:ok, view, _} = live(conn, "/area-captures")
    render_async(view, 1_000)
    assert has_element?(view, "#area-next")
    view |> element("#area-next") |> render_click()
    render_async(view, 1_000)
    assert has_element?(view, "#area-previous")
    assert has_element?(view, "#area-open-#{first.id}")
    view |> form("#area-capture-filters", filters: %{zone_id: first.zone_id}) |> render_submit()
    render_async(view, 1_000)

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
    render_async(view, 1_000)
    assert has_element?(view, "#area-empty")
    {:ok, view, _} = live(conn, "/area-captures/999999999999999999999999")
    render_async(view, 1_000)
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
    render_async(view, 1_000)
    {:ok, _} = Sentinel.AreaCaptures.close(e, DateTime.utc_now())
    send(view.pid, {:area_capture, :close, e.id})
    send(view.pid, :refresh)
    render_async(view, 1_000)
    assert has_element?(view, "#area-detail-metadata", "Fin")
    refute has_element?(view, "#area-detail-metadata", "Abierto")
    assert has_element?(view, "#area-open-#{e.id}")
  end
end
