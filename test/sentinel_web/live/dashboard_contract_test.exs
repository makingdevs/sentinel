defmodule SentinelWeb.DashboardContractTest do
  use SentinelWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Sentinel.AreaCaptureFixtures

  test "non-LiveView consumer and screen share the persisted day and exact cutoff", %{conn: conn} do
    episode = episode_fixture()
    image_fixture(episode)
    {:ok, view, _} = live(conn, "/dashboard")
    html = render_async(view, 5_000)

    [cutoff] =
      html
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#dashboard-cutoff")
      |> LazyHTML.attribute("data-as-of")

    {:ok, as_of, 0} = DateTime.from_iso8601(cutoff)

    assert {:ok, dto} =
             Sentinel.Activity.daily_summary(Sentinel.LocalTime.date(as_of), as_of: as_of)

    for key <- ~w(crossings captures), value = dto["totals"][key] do
      assert has_element?(view, "#metric-#{key} p", to_string(value))
    end

    assert dto["totals"]["episodes"] == 1
    assert dto["totals"]["captures"] == 2
    assert dto["as_of"] == cutoff
    assert {:ok, encoded} = Jason.encode(dto)
    refute encoded =~ episode.snapshot_key
  end
end
