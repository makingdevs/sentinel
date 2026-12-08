defmodule Sentinel.AreaCaptures.PersistenceTest do
  use Sentinel.DataCase, async: false
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.AreaCaptures
  alias Sentinel.AreaCaptures.{Encoder, Persistence, Storage}

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    previous = Application.get_env(:sentinel, :area_captures, [])

    Application.put_env(
      :sentinel,
      :area_captures,
      Keyword.put(previous, :root, Path.join(dir, "private"))
    )

    on_exit(fn -> Application.put_env(:sentinel, :area_captures, previous) end)
    :ok
  end

  test "one frozen JPEG, continuous presence, unknown/restart, closure and reentry" do
    p = packet_fixture()
    area = hd(p.areas)
    assert {:ok, {m, :open, first}} = Persistence.process(p, area, nil)
    {:ok, path} = Storage.path(first.snapshot_key)
    assert {:ok, <<255, 216, _::binary>> = jpeg} = File.read(path)
    assert byte_size(jpeg) == first.byte_size
    assert {:ok, %{mode: mode}} = File.stat(path)
    assert Bitwise.band(mode, 0o777) == 0o600

    assert {:ok, {_m, :seen, same}} =
             Persistence.process(%{p | observation: 2, observed_at: 200}, area, m)

    assert same.id == first.id
    assert File.read!(path) == jpeg
    # Restart/takeover hydrates the open row and never encodes another image.
    p = %{p | generation: "takeover", observation: 3, observed_at: 30_000}
    assert {:ok, {m, :seen, same}} = Persistence.process(p, area, nil)
    assert same.id == first.id
    empty = %{area | state: :empty, counts: %{0 => 0}}
    {:ok, {m, :none, _}} = Persistence.process(%{p | observation: 4}, empty, m)

    m =
      Enum.reduce(1..19, m, fn n, m ->
        {:ok, {m, :none, _}} =
          Persistence.process(%{p | observation: n + 4, observed_at: 30_000 + n * 500}, empty, m)

        m
      end)

    {:ok, {m, :close, closed}} =
      Persistence.process(%{p | observation: 24, observed_at: 40_000}, empty, m)

    assert closed.ended_at
    new_area = %{area | episode_key: Ecto.UUID.generate()}

    {:ok, {_, :open, second}} =
      Persistence.process(%{p | observation: 25, observed_at: 40_100}, new_area, m)

    assert second.id != first.id
    assert AreaCaptures.count_episodes() == 2
    assert length(Path.wildcard(Path.join(Storage.root(), "*.jpg"))) == 2
  end

  test "DB rollback removes only owned image; failure can be retried" do
    p = packet_fixture(%{quality: "invalid"})
    assert {:error, %Ecto.Changeset{}} = Persistence.process(p, hd(p.areas), nil)
    assert AreaCaptures.count_episodes() == 0
    assert Path.wildcard(Path.join(Storage.root(), "*")) == []
    assert {:ok, _} = Persistence.process(%{p | quality: "principal"}, hd(p.areas), nil)
    assert AreaCaptures.count_episodes() == 1
  end

  test "JPEG/frame bounds and private path validation", %{tmp_dir: dir} do
    assert {:error, :invalid_frame} = Encoder.encode(%{width: 1281, height: 1, payload: <<>>})
    assert {:error, :invalid_frame} = Encoder.encode(%{width: 1, height: 1, payload: <<>>})
    assert {:error, _} = Storage.path("../outside.jpg")
    key = Storage.new_key()
    :ok = File.mkdir_p(Storage.root())
    :ok = File.ln_s(dir, Path.join(Storage.root(), key))
    assert {:error, _} = Storage.path(key)
    config = Application.get_env(:sentinel, :area_captures)

    Application.put_env(
      :sentinel,
      :area_captures,
      Keyword.put(config, :root, Path.expand("priv/static"))
    )

    assert {:error, _} = Storage.path(Storage.new_key())

    Application.put_env(
      :sentinel,
      :area_captures,
      Keyword.put(config, :root, Sentinel.VisitorCounting.Snapshots.root())
    )

    assert {:error, _} = Storage.path(Storage.new_key())
  end

  test "ambiguous commit keeps the committed JPEG and retry deduplicates" do
    p = packet_fixture()
    area = hd(p.areas)

    disconnect_after_commit = fn camera, zone, fun ->
      {:ok, _} = AreaCaptures.with_zone_lock(camera, zone, fun)
      raise DBConnection.ConnectionError, message: "lost commit acknowledgement"
    end

    assert {:error, DBConnection.ConnectionError} =
             Persistence.process(p, area, nil, transact: disconnect_after_commit)

    [episode] = AreaCaptures.list_episodes()
    {:ok, path} = Storage.path(episode.snapshot_key)
    assert File.regular?(path)
    assert {:ok, {_, :seen, same}} = Persistence.process(p, area, nil)
    assert same.id == episode.id
    assert length(Path.wildcard(Path.join(Storage.root(), "*.jpg"))) == 1
  end

  test "crossing retention never prunes area records or JPEGs" do
    p = packet_fixture(%{at: DateTime.add(DateTime.utc_now(), -400, :day)})
    {:ok, {_, :open, episode}} = Persistence.process(p, hd(p.areas), nil)
    assert %{deleted: 0} = Sentinel.VisitorCounting.Retention.prune(dry_run: false, days: 1)
    assert AreaCaptures.get_episode(episode.id)
    {:ok, path} = Storage.path(episode.snapshot_key)
    assert File.regular?(path)
  end
end
