defmodule Sentinel.MediaStorage.StreamTest do
  use Sentinel.DataCase, async: false
  import Sentinel.MediaStorageFixtures
  alias Sentinel.MediaStorage
  alias Sentinel.MediaStorage.Deletion
  alias Sentinel.Monitoring.{FileStorage, Stream}

  @tag :tmp_dir
  test "remote reads use the current generation and reconnect preserves old cleanup", %{
    tmp_dir: directory
  } do
    previous = MediaStorage.config()
    Application.put_env(:sentinel, :media_storage, s3_options(__MODULE__))
    Application.put_env(:sentinel, :media_test_owner, self())

    on_exit(fn ->
      Application.put_env(:sentinel, :media_storage, previous)
      Application.delete_env(:sentinel, :media_test_owner)
    end)

    stub_s3(__MODULE__)

    start_supervised!(
      {DynamicSupervisor, name: Sentinel.TestMediaSupervisor, strategy: :one_for_one}
    )

    worker =
      start_supervised!(
        {Stream,
         key: {"remote-camera", "secundaria"},
         directory: directory,
         source_url: "rtsp://example.test/media",
         pipeline_module: Sentinel.TestMediaPipeline}
      )

    assert_receive {:media_started, media, options}, 5_000
    Req.Test.allow(__MODULE__, self(), worker)

    storage = %FileStorage{
      directory: options.directory,
      object_prefix: options.object_prefix,
      storage_options: options.storage_options,
      generation: options.generation,
      owner: worker
    }

    assert {:ok, _} = FileStorage.store(:master, "index.m3u8", "#EXTM3U\n", %{}, %{}, storage)
    send(worker, {:pipeline_ready, media})
    assert {:ok, "#EXTM3U\n"} = Stream.file(worker, "index.m3u8")
    assert {:error, :enoent} = Stream.file(worker, "missing.m4s")
    GenServer.stop(media, :normal)
    assert_receive {:media_started, _new_media, new_options}, 5_000
    assert options.object_prefix != new_options.object_prefix
    assert length(Repo.all(Deletion)) == 2
    assert {:error, :stream_unavailable} = Stream.file(worker, "index.m3u8")
  end
end
