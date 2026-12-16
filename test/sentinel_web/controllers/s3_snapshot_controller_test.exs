defmodule SentinelWeb.S3SnapshotControllerTest do
  use SentinelWeb.ConnCase, async: false
  import Sentinel.MediaStorageFixtures
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.MediaStorage

  setup do
    previous = MediaStorage.config()
    Application.put_env(:sentinel, :media_storage, s3_options(__MODULE__))
    on_exit(fn -> Application.put_env(:sentinel, :media_storage, previous) end)
    stub_s3(__MODULE__)
    packet = packet_fixture()

    {:ok, {_, :open, episode}} =
      Sentinel.AreaCaptures.Persistence.process(packet, hd(packet.areas), nil)

    {:ok, event, :inserted} =
      Sentinel.VisitorCounting.Persistence.save(
        %{
          camera_id: "division-1",
          rule_revision: 1,
          crossed_at: DateTime.utc_now(),
          direction: "entry",
          tracking_session_id: "proxy",
          track_id: 1,
          crossing_number: 1,
          confidence: 0.9,
          bbox: %{},
          dedupe_key: "proxy"
        },
        "visitor jpeg"
      )

    %{paths: ["/area-captures/#{episode.id}/snapshot", "/visitors/events/#{event.id}/snapshot"]}
  end

  test "proxy preserves private headers and authorization", %{conn: conn, paths: paths} do
    for path <- paths do
      response = get(conn, path)
      assert response.status == 200
      assert get_resp_header(response, "cache-control") == ["private, no-store"]
      assert get_resp_header(response, "x-content-type-options") == ["nosniff"]
      assert get(%{conn | remote_ip: {203, 0, 113, 10}}, path).status == 403
    end
  end

  test "missing objects are 404, outages and denied S3 permissions are 503", %{
    conn: conn,
    paths: paths
  } do
    for {status, body, expected} <- [
          {404, "<Error><Code>NoSuchKey</Code></Error>", 404},
          {503, "upstream details", 503},
          {403, "credential details", 503}
        ] do
      Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, status, body))

      for path <- paths do
        response = get(conn, path)
        assert response.status == expected
        refute response.resp_body =~ "details"
      end
    end
  end
end
