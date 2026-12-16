defmodule Sentinel.MediaStorage.HlsTest do
  use ExUnit.Case, async: true
  import Sentinel.MediaStorageFixtures
  alias Sentinel.Monitoring.FileStorage

  setup do
    %{
      objects: stub_s3(__MODULE__),
      storage:
        FileStorage.init(%FileStorage{
          directory: "/unused",
          object_prefix: "session/",
          storage_options: s3_options(__MODULE__),
          owner: self(),
          generation: "generation"
        })
    }
  end

  test "publishes segments before a referencing manifest and reports progress", %{
    storage: storage,
    objects: objects
  } do
    manifest = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:4,\nvideo.m4s\n"

    assert {{:error, :unpublished_segment}, ^storage} =
             FileStorage.store(:master, "index.m3u8", manifest, %{}, %{}, storage)

    assert :ets.tab2list(objects) == []
    assert {:ok, storage} = FileStorage.store(:track, "init.mp4", "header", %{}, %{}, storage)
    assert {:ok, storage} = FileStorage.store(:track, "video.m4s", "segment", %{}, %{}, storage)
    assert_receive {:media_published, "generation"}
    assert {:ok, storage} = FileStorage.store(:master, "index.m3u8", manifest, %{}, %{}, storage)
    assert [{_, ^manifest}] = :ets.lookup(objects, "test/hls/session/index.m3u8")
    assert {:ok, _} = FileStorage.remove(:track, "video.m4s", %{}, storage)
    refute :ets.member(objects, "test/hls/session/video.m4s")
  end

  test "failed upload never publishes a manifest or progress", %{storage: storage} do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 503, "failed"))

    assert {{:error, :unavailable}, ^storage} =
             FileStorage.store(:track, "video.m4s", "segment", %{}, %{}, storage)

    refute_received {:media_published, _}
  end
end
