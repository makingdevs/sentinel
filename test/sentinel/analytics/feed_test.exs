defmodule Sentinel.Analytics.FeedTest do
  use ExUnit.Case, async: false
  alias Sentinel.Analytics.{Feed, Subscription}

  setup do
    previous = Application.get_env(:sentinel, :shared_analytics, [])

    Application.put_env(:sentinel, :shared_analytics,
      pipeline_module: Sentinel.TestSharedMediaPipeline
    )

    Application.put_env(:sentinel, :shared_media_test_owner, self())

    start_supervised!(
      {DynamicSupervisor, name: Sentinel.TestSharedMediaSupervisor, strategy: :one_for_one}
    )

    on_exit(fn ->
      Application.put_env(:sentinel, :shared_analytics, previous)
      Application.delete_env(:sentinel, :shared_media_test_owner)
    end)

    camera = Ecto.UUID.generate()
    rule = %Sentinel.VisitorCounting.Rule{camera_id: camera, engine: "elixir"}
    zones = %Sentinel.DetectionZones.ZoneSet{camera_id: camera, capture_engine: "elixir"}
    common = %{owner: self(), source_url: "rtsp://example.test/#{camera}"}

    %{
      areas:
        Map.merge(common, %{
          camera_id: camera,
          engine: "elixir",
          zones: zones,
          generation: "areas"
        }),
      crossings: Map.merge(common, %{rule: rule, session: "crossings"})
    }
  end

  defp lease(role, options, id) do
    start_supervised!(Supervisor.child_spec({Subscription, role: role, options: options}, id: id))
  end

  test "matching consumers start one media graph, replay status and detach independently", ctx do
    area = lease(:areas, ctx.areas, :areas)
    assert_receive {:shared_media_started, media, options}
    assert options.zones == ctx.areas.zones
    assert options.rule == nil
    feed = options.owner
    send(feed, {:shared_status, media, :active})
    assert_receive {:area_status, ^area, :active}
    crossing = lease(:crossings, ctx.crossings, :crossings)
    assert_receive {:shared_media_config, ^media, %{rule: rule, zones: zones}}
    assert rule == ctx.crossings.rule
    assert zones == ctx.areas.zones
    assert_receive {:analytics_status, ^crossing, :active}
    refute_received {:shared_media_started, _, _}
    send(feed, {:shared_progress, media, :crossings, 2})
    send(feed, {:shared_progress, media, :areas, 0})
    assert_receive {:analytics_progress, ^crossing, 2}
    assert_receive {:area_progress, ^area}
    refute_received {:area_progress, ^crossing}
    # Stale pipeline messages must not affect the subscribers.
    send(feed, {:shared_status, self(), :error})
    _ = :sys.get_state(feed)
    refute_received {:analytics_status, ^crossing, :error}
    stop_supervised!(:areas)
    assert_receive {:shared_media_config, ^media, %{zones: nil, rule: ^rule}}
    send(feed, {:shared_progress, media, :crossings, 1})
    assert_receive {:analytics_progress, ^crossing, 1}
    media_ref = Process.monitor(media)
    feed_ref = Process.monitor(feed)
    stop_supervised!(:crossings)
    assert_receive {:DOWN, ^media_ref, :process, ^media, :normal}
    assert_receive {:DOWN, ^feed_ref, :process, ^feed, :normal}
  end

  test "reverse startup/leave order keeps areas alive and rejects duplicate roles", ctx do
    _crossing = lease(:crossings, ctx.crossings, :crossings)
    assert_receive {:shared_media_started, media, options}
    area = lease(:areas, ctx.areas, :areas)
    assert_receive {:shared_media_config, ^media, %{rule: _, zones: zones}}
    assert zones == ctx.areas.zones
    assert {:error, :role_in_use} = Feed.subscribe(:areas, ctx.areas)
    stop_supervised!(:crossings)
    assert_receive {:shared_media_config, ^media, %{rule: nil, zones: ^zones}}
    send(options.owner, {:shared_status, media, :active})
    assert_receive {:area_status, ^area, :active}
    refute_received {:shared_media_started, _, _}
  end

  test "different camera, source or engine never shares detections", ctx do
    _area = lease(:areas, ctx.areas, :areas)
    assert_receive {:shared_media_started, first, _}

    for {change, id} <- [
          {%{source_url: ctx.crossings.source_url <> "/other"}, :url},
          {%{rule: %{ctx.crossings.rule | engine: "python"}}, :engine},
          {%{rule: %{ctx.crossings.rule | camera_id: "other"}}, :camera}
        ] do
      lease(:crossings, Map.merge(ctx.crossings, change), id)
      assert_receive {:shared_media_started, media, _}
      assert media != first
    end
  end

  test "media death ends both leases, reconnect races still create one feed", ctx do
    area = lease(:areas, ctx.areas, :areas)
    assert_receive {:shared_media_started, media, _}
    crossing = lease(:crossings, ctx.crossings, :crossings)
    assert_receive {:shared_media_config, ^media, _}
    area_ref = Process.monitor(area)
    crossing_ref = Process.monitor(crossing)
    GenServer.stop(media, :normal)
    assert_receive {:DOWN, ^area_ref, :process, ^area, :normal}
    assert_receive {:DOWN, ^crossing_ref, :process, ^crossing, :normal}
    # Simultaneous independent reconnect attempts use the Registry uniqueness boundary.
    opts = [{:areas, ctx.areas}, {:crossings, ctx.crossings}]

    results =
      Task.async_stream(opts, fn {role, options} ->
        {:ok, lease, lease} = Subscription.start(role, options)
        lease
      end)
      |> Enum.to_list()

    assert Enum.all?(results, &match?({:ok, pid} when is_pid(pid), &1))
    assert_receive {:shared_media_started, next, _}
    assert next != media
    assert_receive {:shared_media_config, ^next, _}
    refute_received {:shared_media_started, _, _}
    for {:ok, pid} <- results, do: Subscription.stop(pid)
  end

  test "a subscriber dying before join cannot leak an empty registered feed", ctx do
    owner =
      start_supervised!(%{
        id: :starter,
        start:
          {Task, :start_link,
           [
             fn ->
               receive do
                 :done -> :ok
               end
             end
           ]},
        restart: :temporary
      })

    key = Feed.key(:areas, ctx.areas)
    feed = start_supervised!({Feed, key: key, options: ctx.areas, subscriber: owner})
    ref = Process.monitor(feed)
    send(owner, :done)
    assert_receive {:DOWN, ^ref, :process, ^feed, :normal}
    assert Registry.lookup(Sentinel.Analytics.Registry, key) == []
    refute_received {:shared_media_started, _, _}
  end

  test "owner death removes its lease without ending the other role", ctx do
    area = lease(:areas, ctx.areas, :areas)
    assert_receive {:shared_media_started, media, _}

    owner =
      start_supervised!(%{
        id: :owner,
        start:
          {Task, :start_link,
           [
             fn ->
               receive do
                 :done -> :ok
               end
             end
           ]},
        restart: :temporary
      })

    crossing = lease(:crossings, %{ctx.crossings | owner: owner}, :crossings)
    assert_receive {:shared_media_config, ^media, _}
    ref = Process.monitor(crossing)
    send(owner, :done)
    assert_receive {:DOWN, ^ref, :process, ^crossing, :normal}
    assert_receive {:shared_media_config, ^media, %{rule: nil}}
    assert :sys.get_state(area).feed != nil
  end
end
