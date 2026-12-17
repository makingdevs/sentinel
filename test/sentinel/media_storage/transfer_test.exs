defmodule Sentinel.MediaStorage.TransferTest do
  use Sentinel.DataCase, async: false
  import Sentinel.AreaCaptureFixtures
  import Sentinel.MediaStorageFixtures
  alias Sentinel.MediaStorage
  alias Sentinel.MediaStorage.{Inventory, Transfer}

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    roots = %{
      area_captures: Path.join(dir, "areas"),
      visitor_snapshots: Path.join(dir, "visitors")
    }

    options = Keyword.put(s3_options(__MODULE__), :roots, roots)
    previous = MediaStorage.config()

    Application.put_env(
      :sentinel,
      :media_storage,
      Keyword.put(s3_options(__MODULE__), :backend, :local)
    )

    on_exit(fn -> Application.put_env(:sentinel, :media_storage, previous) end)
    %{options: options, roots: roots, objects: stub_s3(__MODULE__)}
  end

  test "inventory unions episode/image references and reports missing, orphans and symlinks", %{
    options: options,
    roots: roots
  } do
    episode = episode_fixture()
    image_fixture(episode, %{snapshot_key: episode.snapshot_key})
    missing = episode_fixture()
    local = Keyword.put(options, :backend, :local)
    assert :ok = MediaStorage.write(:area_captures, episode.snapshot_key, "original", local)
    orphan = Sentinel.AreaCaptures.Storage.new_key()
    assert :ok = MediaStorage.write(:area_captures, orphan, "orphan", local)
    unsafe = Sentinel.AreaCaptures.Storage.new_key()
    File.ln_s!("/etc/passwd", Path.join(roots.area_captures, unsafe))
    report = Inventory.scan(options)
    assert report.references == 2
    assert report.bytes == 8
    assert report.missing == [{:area_captures, missing.snapshot_key}]
    assert report.orphans == [{:area_captures, orphan}]
    assert {:area_captures, unsafe, :symlink} in report.unsafe
  end

  test "copy verifies SHA-256, resumes after a partial journal tail and preserves originals", %{
    options: options,
    objects: objects,
    tmp_dir: dir
  } do
    episode = episode_fixture()

    assert :ok =
             MediaStorage.write(
               :area_captures,
               episode.snapshot_key,
               "original",
               Keyword.put(options, :backend, :local)
             )

    path = Path.join(dir, "copy.jsonl")
    assert {:ok, %{verified: 1, skipped: 0}} = Transfer.run(:copy, path, options)
    assert [{_, "original"}] = :ets.tab2list(objects)
    File.write!(path, "{\"partial", [:append])
    assert {:ok, %{verified: 0, skipped: 1}} = Transfer.run(:copy, path, options)

    assert {:ok, "original"} =
             MediaStorage.read(
               :area_captures,
               episode.snapshot_key,
               Keyword.put(options, :backend, :local)
             )

    assert {:error, :manifest_target_mismatch} =
             Transfer.run(:copy, path, Keyword.put(options, :s3_prefix, "another"))

    assert {:ok, %{verified: 1}} = Transfer.run(:verify, Path.join(dir, "verify.jsonl"), options)
    :ets.insert(objects, {"test/area-captures/" <> episode.snapshot_key, "changed"})

    assert {:error, %{reason: :integrity_mismatch}} =
             Transfer.run(:verify, Path.join(dir, "verify.jsonl"), options)
  end

  test "partial uploads can resume and remote discrepancies never overwrite", %{
    options: options,
    objects: objects,
    tmp_dir: dir
  } do
    episode = episode_fixture()
    local = Keyword.put(options, :backend, :local)
    assert :ok = MediaStorage.write(:area_captures, episode.snapshot_key, "original", local)
    :ets.insert(objects, {"test/area-captures/" <> episode.snapshot_key, "different"})
    path = Path.join(dir, "copy.jsonl")
    assert {:error, %{reason: :integrity_mismatch}} = Transfer.run(:copy, path, options)
    assert [{_, "different"}] = :ets.tab2list(objects)
    :ets.insert(objects, {"test/area-captures/" <> episode.snapshot_key, "original"})
    assert {:ok, %{verified: 1}} = Transfer.run(:copy, path, options)
    assert :ok = MediaStorage.write(:area_captures, episode.snapshot_key, "mutated source", local)
    assert {:error, %{reason: :source_changed}} = Transfer.run(:copy, path, options)
    assert {:error, %{reason: :source_changed}} = Transfer.run(:copy, path, options)
  end

  test "restore includes new S3 objects created after cutover and never deletes sources", %{
    options: options,
    objects: objects,
    tmp_dir: dir
  } do
    episode = episode_fixture()
    :ets.insert(objects, {"test/area-captures/" <> episode.snapshot_key, "new after cutover"})
    path = Path.join(dir, "restore.jsonl")
    assert {:ok, %{verified: 1}} = Transfer.run(:restore, path, options)

    assert {:ok, "new after cutover"} =
             MediaStorage.read(
               :area_captures,
               episode.snapshot_key,
               Keyword.put(options, :backend, :local)
             )

    assert [{_, "new after cutover"}] = :ets.tab2list(objects)
    assert [_replica] = Repo.all(Sentinel.MediaStorage.Replica)
  end

  test "reconcile queues copies whose DB references disappeared after initial upload", %{
    options: options,
    objects: objects,
    tmp_dir: dir
  } do
    episode = episode_fixture()

    assert :ok =
             MediaStorage.write(
               :area_captures,
               episode.snapshot_key,
               "old",
               Keyword.put(options, :backend, :local)
             )

    path = Path.join(dir, "copy.jsonl")
    assert {:ok, _} = Transfer.run(:copy, path, options)
    Repo.delete!(episode)
    assert {:ok, %{tracked: 1}} = Transfer.run(:reconcile, path, options)
    assert [{_, :ok}] = Sentinel.MediaStorage.Cleanup.drain()
    assert :ets.tab2list(objects) == []
  end

  test "bounded copy reports progress and releases its lock after callback failure", %{
    options: options,
    tmp_dir: dir
  } do
    local = Keyword.put(options, :backend, :local)

    for _ <- 1..2 do
      episode = episode_fixture()
      assert :ok = MediaStorage.write(:area_captures, episode.snapshot_key, "original", local)
    end

    owner = self()
    path = Path.join(dir, "bounded.jsonl")
    progress = fn report -> send(owner, {:progress, report}) end

    assert {:ok, %{verified: 1, bytes: 8}} =
             Transfer.run(:copy, path, Keyword.merge(options, limit: 1, progress: progress))

    assert_receive {:progress, %{verified: 1, bytes: 8}}
    refute_received {:progress, _}

    failing_path = Path.join(dir, "callback.jsonl")

    assert_raise RuntimeError, "callback failed", fn ->
      Transfer.run(
        :verify,
        failing_path,
        Keyword.merge(options, limit: 1, progress: fn _ -> raise "callback failed" end)
      )
    end

    lock = "sentinel-media-transfer:" <> Path.expand(failing_path)

    assert {:ok, %{rows: [[false]]}} =
             Repo.query("SELECT pg_advisory_unlock(hashtextextended($1, 0))", [lock])
  end

  test "invalid concurrency raises and complete malformed journal entries are rejected", %{
    options: options,
    tmp_dir: dir
  } do
    for concurrency <- [nil, false, 0, 9, 1.5, "4"] do
      assert_raise ArgumentError, "concurrency must be 1..8", fn ->
        Transfer.run(
          :copy,
          Path.join(dir, "invalid.jsonl"),
          Keyword.put(options, :concurrency, concurrency)
        )
      end
    end

    path = Path.join(dir, "manifest.jsonl")
    assert {:ok, _} = Transfer.run(:copy, path, options)
    File.write!(path, "{}\n", [:append])
    assert {:error, :invalid_manifest} = Transfer.run(:copy, path, options)
  end
end
