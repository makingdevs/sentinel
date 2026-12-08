defmodule SentinelWeb.AreaCaptureSnapshotControllerTest do
  use SentinelWeb.ConnCase, async: false
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.AreaCaptures.Storage

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    previous = Application.get_env(:sentinel, :area_captures, [])

    Application.put_env(
      :sentinel,
      :area_captures,
      Keyword.put(previous, :root, Path.join(dir, "private"))
    )

    p = packet_fixture()
    {:ok, {_, :open, episode}} = Sentinel.AreaCaptures.Persistence.process(p, hd(p.areas), nil)
    on_exit(fn -> Application.put_env(:sentinel, :area_captures, previous) end)
    %{episode: episode}
  end

  test "local image has private headers; remote, missing and malformed IDs are rejected", %{
    conn: conn,
    episode: e
  } do
    response = get(conn, ~p"/area-captures/#{e.id}/snapshot")
    assert <<255, 216, _::binary>> = response(response, 200)
    assert get_resp_header(response, "cache-control") == ["private, no-store"]
    assert get_resp_header(response, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(response, "content-type") == ["image/jpeg; charset=utf-8"]

    assert response(
             get(%{conn | remote_ip: {203, 0, 113, 2}}, ~p"/area-captures/#{e.id}/snapshot"),
             403
           )

    for id <- ["missing", "0", "999999999999999999999999"],
        do: assert(response(get(conn, "/area-captures/#{id}/snapshot"), 404))
  end

  test "additional images retain private access and cannot be read under another episode", %{
    conn: conn,
    episode: episode
  } do
    image = image_fixture(episode)
    :ok = Storage.write(image.snapshot_key, <<255, 216, 255, 217>>)
    id = "#{episode.id}-#{image.id}"
    response = get(conn, "/area-captures/#{id}/snapshot")
    assert response(response, 200) == <<255, 216, 255, 217>>
    assert get_resp_header(response, "cache-control") == ["private, no-store"]

    assert response(
             get(%{conn | remote_ip: {203, 0, 113, 2}}, "/area-captures/#{id}/snapshot"),
             403
           )

    other = episode_fixture()
    assert response(get(conn, "/area-captures/#{other.id}-#{image.id}/snapshot"), 404)
  end

  test "missing image or symlink returns 404", %{conn: conn, episode: e} do
    {:ok, path} = Storage.path(e.snapshot_key)
    File.rm!(path)
    assert response(get(conn, ~p"/area-captures/#{e.id}/snapshot"), 404)
    File.ln_s!("/etc/passwd", path)
    assert response(get(conn, ~p"/area-captures/#{e.id}/snapshot"), 404)
  end
end
