defmodule SentinelWeb.NavigationTest do
  use ExUnit.Case, async: true
  import Phoenix.LiveViewTest
  alias SentinelWeb.Navigation

  @paths [
    "/",
    "/dashboard",
    "/reports/operations",
    "/cameras",
    "/visitors",
    "/area-captures",
    "/cameras/catalog"
  ]

  test "section labels include a safe fallback" do
    assert Navigation.label("catalog") == "Administrar canales"
    assert Navigation.label("unknown") == "Inicio"
  end

  test "access filters canonical destinations in the same order" do
    assert Enum.map(Navigation.destinations(true), & &1.path) == @paths
    assert Enum.map(Navigation.destinations(), & &1.path) == ["/", "/cameras"]
    assert Enum.map(Navigation.destinations(false), & &1.path) == ["/", "/cameras"]
  end

  test "each presentation has exactly one active destination, including catalog" do
    for active <- Navigation.destinations(true),
        id <- ["desktop-navigation", "mobile-navigation"] do
      document =
        render_component(&Navigation.menu/1,
          id: id,
          active_page: active.key,
          visitor_access?: true
        )
        |> LazyHTML.from_fragment()

      assert LazyHTML.query(document, "a") |> LazyHTML.attribute("href") == @paths

      assert LazyHTML.query(document, "[aria-current=page]") |> LazyHTML.attribute("id") == [
               "#{id}-#{active.key}"
             ]
    end
  end

  test "restricted menu omits empty groups" do
    document = render_component(&Navigation.menu/1, id: "remote") |> LazyHTML.from_fragment()
    assert LazyHTML.query(document, "section") |> Enum.count() == 2
    assert LazyHTML.query(document, "a") |> LazyHTML.attribute("href") == ["/", "/cameras"]
  end
end
