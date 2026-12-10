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

  test "additional arrivals save immutable images in one episode and retry deduplicates" do
    p = packet_fixture()
    area = hd(p.areas)
    {:ok, {memory, :open, episode}} = Persistence.process(p, area, nil)
    more = %{area | counts: %{0 => 2}}
    # A fleeting increase must not produce another image.
    {:ok, {memory, :seen, _}} =
      Persistence.process(
        %{p | observation: 2, observed_at: 500, at: DateTime.add(p.at, 500, :millisecond)},
        more,
        memory
      )

    {:ok, {memory, :seen, _}} =
      Persistence.process(
        %{p | observation: 3, observed_at: 1000, at: DateTime.add(p.at, 1000, :millisecond)},
        area,
        memory
      )

    memory =
      Enum.reduce(3..19, memory, fn n, m ->
        {:ok, {m, :seen, _}} =
          Persistence.process(
            %{
              p
              | observation: n + 1,
                observed_at: n * 500,
                at: DateTime.add(p.at, n * 500, :millisecond)
            },
            more,
            m
          )

        # A repeated detector observation must preserve the candidate without adding samples.
        repeated = %{
          p
          | observation: n + 1,
            observed_at: n * 500,
            at: DateTime.add(p.at, n * 500, :millisecond)
        }

        {:ok, {m, :none, _}} = Persistence.process(repeated, more, m)
        m
      end)

    final = %{
      p
      | observation: 21,
        observed_at: 10_000,
        at: DateTime.add(p.at, 10_000, :millisecond)
    }

    assert {:error, %Ecto.Changeset{}} =
             Persistence.process(%{final | quality: "invalid"}, more, memory)

    assert AreaCaptures.count_images() == 1
    assert length(Path.wildcard(Path.join(Storage.root(), "*.jpg"))) == 1

    disconnect = fn camera, zone, fun ->
      {:ok, _} = AreaCaptures.with_zone_lock(camera, zone, fun)
      raise DBConnection.ConnectionError, message: "lost additional image acknowledgement"
    end

    assert {:error, DBConnection.ConnectionError} =
             Persistence.process(final, more, memory, transact: disconnect)

    assert {:ok, {memory, :capture, same}} = Persistence.process(final, more, memory)
    assert same.id == episode.id
    assert AreaCaptures.count_episodes() == 1
    assert AreaCaptures.count_images() == 2
    [extra, first] = AreaCaptures.list_images()
    assert extra.episode_id == first.episode_id
    assert first.snapshot_key == episode.snapshot_key
    assert extra.snapshot_key != first.snapshot_key
    assert extra.counts == %{"0" => 2}
    assert extra.captured_at == final.at
    assert AreaCaptures.get_image(extra.id).snapshot_key == extra.snapshot_key
    assert AreaCaptures.get_image("#{episode.id}-9223372036854775808") == nil
    assert length(Path.wildcard(Path.join(Storage.root(), "*.jpg"))) == 2
    assert {:ok, {_, :none, _}} = Persistence.process(final, more, memory)
    assert {:ok, {_, :seen, _}} = Persistence.process(%{final | generation: "restart"}, more, nil)
    assert AreaCaptures.count_images() == 2
    # Range and histogram count the additional image at its own timestamp.
    filters = %{"from" => final.at, "until" => DateTime.add(final.at, 1)}
    assert [only] = AreaCaptures.list_images(filters)
    assert only.id == extra.id
    assert {:ok, %{total: 1}} = Sentinel.AreaCaptures.Timeline.activity(filters)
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
