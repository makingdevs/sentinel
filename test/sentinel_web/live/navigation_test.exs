defmodule SentinelWeb.NavigationLiveTest do
  use SentinelWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Sentinel.MonitoringFixtures
  import Sentinel.AreaCaptureFixtures

  setup :camera_catalog_fixture_setup
  defp camera_catalog_fixture_setup(_), do: camera_catalog_fixture()

  @routes [
    {"/dashboard", "dashboard"},
    {"/reports/operations", "operations"},
    {"/cameras", "cameras"},
    {"/cameras/catalog", "catalog"},
    {"/visitors?mode=range", "visitors"},
    {"/area-captures?zone_id=historical", "areas"}
  ]

  for {path, key} <- @routes do
    test "canonical navigation and active section on #{path}", %{conn: conn} do
      {:ok, view, _} = live(conn, unquote(path))
      assert_navigation(view, unquote(key), true)
      assert has_element?(view, "#main-content[tabindex='-1']")
      refute has_element?(view, "main main")

      assert has_element?(
               view,
               "#navigation-toggle[aria-controls=mobile-navigation-dialog][aria-expanded=false]"
             )
    end
  end

  test "detail patches preserve section and canonical menu URLs", %{conn: conn} do
    episode = episode_fixture()
    {:ok, view, _} = live(conn, "/area-captures")
    render_async(view, 5_000)
    view |> element("#area-open-#{episode.id}") |> render_click()
    render_async(view, 5_000)
    assert has_element?(view, "#area-detail")
    assert_navigation(view, "areas", true)
    view |> element("#area-close-detail") |> render_click()
    assert_navigation(view, "areas", true)

    {:ok, history, _} = live(conn, "/visitors/events/999999999999?mode=range")
    render_async(history, 5_000)
    assert_navigation(history, "visitors", true)
  end

  test "remote cameras have only the two public destinations", %{conn: conn} do
    conn = %{conn | remote_ip: {203, 0, 113, 1}}
    conn = put_private(conn, :live_view_connect_info, %{peer_data: %{address: conn.remote_ip}})
    {:ok, view, _} = live(conn, "/cameras")
    assert_navigation(view, "cameras", false)
  end

  test "private destinations retain HTTP and socket guards", %{conn: conn} do
    for {path, _} <- @routes, path != "/cameras" do
      assert response(get(%{conn | remote_ip: {203, 0, 113, 1}}, path), 403)

      remote_socket =
        put_private(conn, :live_view_connect_info, %{peer_data: %{address: {203, 0, 113, 1}}})

      assert {:error, {:redirect, %{to: "/cameras"}}} = live(remote_socket, path)
    end
  end

  defp assert_navigation(view, key, local?) do
    document = view |> render() |> LazyHTML.from_fragment()
    expected = Enum.map(SentinelWeb.Navigation.destinations(local?), & &1.path)

    for id <- ["desktop-navigation", "mobile-navigation"] do
      assert document |> LazyHTML.query("##{id} a") |> LazyHTML.attribute("href") == expected

      assert document |> LazyHTML.query("##{id} [aria-current=page]") |> LazyHTML.attribute("id") ==
               ["#{id}-#{key}"]

      assert has_element?(view, "##{id}-#{key}[aria-current=page]")
    end
  end
end
