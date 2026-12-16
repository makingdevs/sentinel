defmodule Sentinel.MediaStorage.CleanupTest do
  use Sentinel.DataCase, async: false
  import Sentinel.MediaStorageFixtures
  alias Sentinel.MediaStorage.{Cleanup, Deletion}
  alias Sentinel.VisitorCounting.{Persistence, Retention}
  alias Sentinel.MediaStorage
  @moduletag :tmp_dir

  setup do
    previous = MediaStorage.config()
    Application.put_env(:sentinel, :media_storage, s3_options(__MODULE__))
    on_exit(fn -> Application.put_env(:sentinel, :media_storage, previous) end)
    %{objects: stub_s3(__MODULE__)}
  end

  defp attrs(key) do
    %{
      camera_id: "division-1",
      rule_revision: 1,
      crossed_at: DateTime.add(DateTime.utc_now(), -10, :day),
      direction: "entry",
      tracking_session_id: "s3",
      track_id: 1,
      crossing_number: 1,
      confidence: 0.9,
      bbox: %{},
      dedupe_key: key
    }
  end

  test "retention commits a durable deletion before remote failure and retries later", %{
    objects: objects
  } do
    assert {:ok, event, :inserted} = Persistence.save(attrs("retention"), "jpeg")
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 503, "unavailable"))
    assert %{deleted: 1, file_errors: [{_, :unavailable}]} = Retention.prune(dry_run: false)
    refute Repo.get(Sentinel.VisitorCounting.PassageEvent, event.id)
    [deletion] = Repo.all(Deletion)
    assert deletion.attempts == 1
    assert :ets.member(objects, "test/visitor-snapshots/" <> event.snapshot_key)

    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.method == "DELETE"
      :ets.delete(objects, Enum.drop(conn.path_info, 1) |> Enum.join("/"))
      Plug.Conn.send_resp(conn, 204, "")
    end)

    assert [{_, :ok}] = Cleanup.drain(now: DateTime.add(deletion.next_attempt_at, 1))
    assert Repo.all(Deletion) == []
    assert :ets.tab2list(objects) == []
  end

  test "rollback keeps active references and never deletes their objects", %{objects: objects} do
    assert {:ok, event, :inserted} = Persistence.save(attrs("active"), "jpeg")
    assert :ok = Cleanup.compensate(:visitor_snapshots, event.snapshot_key)
    assert :ets.member(objects, "test/visitor-snapshots/" <> event.snapshot_key)
    assert Repo.all(Deletion) == []

    assert {:error, :rollback} =
             Repo.transact(fn ->
               {:ok, _} = Cleanup.enqueue(:visitor_snapshots, event.snapshot_key)
               {:error, :rollback}
             end)

    assert Repo.all(Deletion) == []
  end

  test "an expired HLS lease is cleaned without touching another session", %{objects: objects} do
    options = s3_options(__MODULE__)
    assert :ok = MediaStorage.write(:hls, "old/video.m4s", "old", options)
    assert :ok = MediaStorage.write(:hls, "active/video.m4s", "active", options)
    assert {:ok, old} = Cleanup.enqueue(:hls, "old/", kind: :prefix)

    assert {:ok, active} =
             Cleanup.enqueue(:hls, "active/",
               kind: :prefix,
               next_attempt_at: DateTime.add(DateTime.utc_now(:second), 120)
             )

    assert :ok = Cleanup.renew(active.id)
    assert {:error, :more_objects} = Cleanup.process(old.id)
    assert [{_, :ok}] = Cleanup.drain(now: DateTime.add(DateTime.utc_now(:second), 10))
    assert :ets.member(objects, "test/hls/active/video.m4s")
    refute :ets.member(objects, "test/hls/old/video.m4s")
    assert Repo.get(Deletion, active.id)
  end

  test "deduplication and invalid inserts compensate only the owned upload", %{objects: objects} do
    assert {:ok, event, :inserted} = Persistence.save(attrs("dedupe"), "jpeg")
    assert {:ok, same, :existing} = Persistence.save(attrs("dedupe"), "ignored")
    assert same.id == event.id
    assert {:error, _} = Persistence.save(Map.put(attrs("invalid"), :direction, "invalid"), "bad")
    assert [{_, "jpeg"}] = :ets.tab2list(objects)
    assert Repo.all(Deletion) == []
  end

  test "local retention also deletes registered S3 replicas during migration", %{
    objects: objects,
    tmp_dir: dir
  } do
    previous = Application.get_env(:sentinel, :visitor_counting, [])

    Application.put_env(
      :sentinel,
      :visitor_counting,
      Keyword.put(previous, :snapshot_root, Path.join(dir, "visitors"))
    )

    on_exit(fn -> Application.put_env(:sentinel, :visitor_counting, previous) end)

    Application.put_env(
      :sentinel,
      :media_storage,
      Keyword.put(s3_options(__MODULE__), :backend, :local)
    )

    assert {:ok, event, :inserted} = Persistence.save(attrs("replica"), "jpeg")

    assert {:ok, %{verified: 1}} =
             Sentinel.MediaStorage.Transfer.run(
               :copy,
               Path.join(dir, "copy.jsonl"),
               s3_options(__MODULE__)
             )

    assert [_] = Repo.all(Sentinel.MediaStorage.Replica)
    assert %{deleted: 1, file_errors: []} = Retention.prune(dry_run: false)
    assert :ets.tab2list(objects) == []
    assert Repo.all(Sentinel.MediaStorage.Replica) == []
    assert {:error, :enoent} = Sentinel.VisitorCounting.Snapshots.read(event.snapshot_key)
  end

  test "lost commit acknowledgement keeps the committed object and retry deduplicates", %{
    objects: objects
  } do
    lost_ack = fn callback ->
      {:ok, _} = Repo.transaction(callback)
      raise DBConnection.ConnectionError, message: "lost commit acknowledgement"
    end

    assert {:error, DBConnection.ConnectionError} =
             Persistence.save(attrs("ambiguous"), "jpeg", transact: lost_ack)

    assert {:ok, event, :existing} = Persistence.save(attrs("ambiguous"), "ignored")
    assert [{_, "jpeg"}] = :ets.lookup(objects, "test/visitor-snapshots/" <> event.snapshot_key)
    assert Repo.all(Deletion) == []
  end

  test "failure between upload and commit is compensated", %{objects: objects} do
    rollback = fn callback ->
      Repo.transaction(fn ->
        callback.()
        Repo.rollback(:injected)
      end)
    end

    assert {:error, :injected} = Persistence.save(attrs("rollback"), "jpeg", transact: rollback)
    assert :ets.tab2list(objects) == []
    assert Repo.all(Deletion) == []
  end
end
