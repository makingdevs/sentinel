defmodule SentinelWeb.DashboardRefreshTest do
  use SentinelWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import Sentinel.AreaCaptureFixtures

  # Block task completion after its real query; no test-only assigns or fake context.
  defp intercept(query_match) do
    owner = self()
    handler = {__MODULE__, make_ref()}
    table = :ets.new(:query_barrier, [:set, :public])

    :telemetry.attach(
      handler,
      [:sentinel, :repo, :query],
      fn _, _, metadata, _ ->
        if query_match.(metadata.query) do
          send(owner, {:observed_query, self()})

          if :ets.insert_new(table, {:blocked, true}) do
            send(owner, {:query_blocked, self()})

            receive do
              :release_query ->
                :ok

              {:fail_query, view_pid} ->
                Process.unlink(view_pid)
                Process.exit(self(), :kill)
            after
              10_000 -> exit(:barrier_timeout)
            end
          end
        end
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    handler
  end

  defp activity?(sql), do: String.starts_with?(sql, "WITH crossings")

  test "bursts and events during a load produce one pending load, not one query per event", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/dashboard")
    render_async(view, 5_000)
    intercept(&activity?/1)
    send(view.pid, {:refresh, :activity})
    assert_receive {:query_blocked, task}, 5_000
    assert_receive {:observed_query, ^task}
    for _ <- 1..100, do: send(view.pid, {:passage_saved, 1})
    send(view.pid, {:refresh, :activity})
    render(view)
    refute_receive {:observed_query, _}
    send(task, :release_query)
    assert_receive {:observed_query, _}, 5_000
    render_async(view, 5_000)
    refute has_element?(view, "#dashboard-loading")
    refute has_element?(view, "#dashboard-error")
    refute_receive {:observed_query, _}
  end

  test "filter changes invalidate a slow result and apply the latest selection", %{conn: conn} do
    episode_fixture(%{camera_id: "first"})
    episode_fixture(%{camera_id: "second"})
    {:ok, view, _} = live(conn, "/dashboard?camera_id=first")
    render_async(view, 5_000)
    handler = intercept(&activity?/1)
    send(view.pid, {:refresh, :activity})
    assert_receive {:query_blocked, task}, 5_000
    assert_receive {:observed_query, ^task}
    view |> form("#dashboard-filters", filters: %{camera_id: "second"}) |> render_submit()
    assert has_element?(view, "#dashboard-cutoff", "first")
    send(task, :release_query)
    assert_receive {:observed_query, _}, 5_000
    render_async(view, 5_000)
    :telemetry.detach(handler)
    assert has_element?(view, "#dashboard-cutoff", "second")
    assert has_element?(view, "#metric-captures p", "1")
    refute has_element?(view, "#dashboard-error")
  end

  test "activity failure retains last success, operation remains valid and retry recovers", %{
    conn: conn
  } do
    episode_fixture()
    {:ok, view, _} = live(conn, "/dashboard")
    render_async(view, 5_000)
    handler = intercept(&activity?/1)
    send(view.pid, {:refresh, :activity})
    assert_receive {:query_blocked, task}, 5_000
    ref = Process.monitor(task)
    send(task, {:fail_query, view.pid})
    assert_receive {:DOWN, ^ref, :process, ^task, :killed}
    render_async(view, 5_000)
    assert has_element?(view, "#dashboard-error")
    assert has_element?(view, "#metric-captures p", "1")
    assert has_element?(view, "#operation-cutoff")
    refute has_element?(view, "#operation-error")
    :telemetry.detach(handler)
    view |> element("#dashboard-retry") |> render_click()
    render_async(view, 5_000)
    refute has_element?(view, "#dashboard-error")
  end

  test "operation failure cannot clear durable metrics", %{conn: conn} do
    episode_fixture()
    {:ok, view, _} = live(conn, "/dashboard")
    render_async(view, 5_000)
    handler = intercept(fn sql -> String.contains?(sql, ~s(FROM "cameras")) end)
    send(view.pid, {:refresh, :operation})
    assert_receive {:query_blocked, task}, 5_000
    ref = Process.monitor(task)
    send(task, {:fail_query, view.pid})
    assert_receive {:DOWN, ^ref, :process, ^task, :killed}
    render_async(view, 5_000)
    assert has_element?(view, "#operation-error")
    assert has_element?(view, "#metric-captures p", "1")
    refute has_element?(view, "#dashboard-error")
    :telemetry.detach(handler)
    view |> element("#operation-retry") |> render_click()
    render_async(view, 5_000)
    refute has_element?(view, "#operation-error")
  end

  test "explicit historical day remains selected across polling", %{conn: conn} do
    day = Sentinel.LocalTime.today() |> Date.add(-1) |> Date.to_iso8601()
    {:ok, view, _} = live(conn, "/dashboard?day=#{day}")
    render_async(view, 5_000)
    send(view.pid, :activity_poll)
    render_async(view, 5_000)
    assert has_element?(view, "#dashboard-cutoff", Sentinel.LocalTime.display_date(day))
  end

  test "branch change during operation load discards its old result and refreshes all three charts",
       %{conn: conn} do
    first = Sentinel.OperationalReportFixtures.operational_source(%{branch: "Primera"})
    Sentinel.OperationalReportFixtures.operational_source(%{branch: "Primera"})
    second = Sentinel.OperationalReportFixtures.operational_source(%{branch: "Segunda"})
    {:ok, view, _} = live(conn, "/dashboard?branch_id=#{first.branch_id}")
    render_async(view, 5_000)
    assert has_element?(view, "#operation-cutoff", "2 cámaras")
    handler = intercept(fn sql -> String.contains?(sql, ~s(FROM "cameras")) end)
    send(view.pid, {:refresh, :operation})
    assert_receive {:query_blocked, task}, 5_000

    view
    |> form("#dashboard-filters", filters: %{branch_id: to_string(second.branch_id)})
    |> render_submit()

    send(task, :release_query)
    render_async(view, 5_000)
    render_async(view, 5_000)
    :telemetry.detach(handler)
    assert has_element?(view, "#operation-cutoff", "1 cámaras")
    assert has_element?(view, "#dashboard-view-crossings[href*='branch_id=#{second.branch_id}']")
    assert has_element?(view, "#dashboard-timeline")
    assert has_element?(view, "#dashboard-crossing-chart")
    assert has_element?(view, "#dashboard-area-chart")

    for {state, _label, accent} <- SentinelWeb.ProcessingStates.all(),
        class <- String.split(accent) do
      assert has_element?(view, "#operation-state-#{state}[class*='#{class}']")
    end
  end
end
