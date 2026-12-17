defmodule Sentinel.AreaCaptures.ContextTest do
  use Sentinel.DataCase, async: true
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.AreaCaptures

  test "page bounds and invalid pages preserve the first or last bounded page" do
    episode = episode_fixture()

    for page <- [nil, "2", 1.5, false, -1, 0, 1] do
      assert AreaCaptures.list_episodes(%{}, page) == [episode]
      assert [%{episode_id: id}] = AreaCaptures.list_images(%{}, page)
      assert id == episode.id
    end

    for page <- [10_000, 10_001] do
      assert AreaCaptures.list_episodes(%{}, page) == []
      assert AreaCaptures.list_images(%{}, page) == []
    end
  end

  test "seen and close never move behind the last observation" do
    episode = episode_fixture()
    earlier = DateTime.add(episode.last_seen_at, -1)
    later = DateTime.add(episode.last_seen_at, 1)

    assert {:ok, seen} = AreaCaptures.seen(episode, earlier)
    assert seen.last_seen_at == episode.last_seen_at
    assert {:ok, seen} = AreaCaptures.seen(seen, later)
    assert seen.last_seen_at == later
    assert {:ok, closed} = AreaCaptures.close(seen, earlier)
    assert closed.ended_at == later
  end

  test "historical snapshots survive without camera or zone records and paginate" do
    first = episode_fixture()
    for _ <- 1..24, do: episode_fixture()
    assert length(AreaCaptures.list_episodes()) == 24
    assert length(AreaCaptures.list_episodes(%{}, 2)) == 1
    assert AreaCaptures.count_episodes() == 25
    assert AreaCaptures.get_episode(to_string(first.id)).zone_name == "Entrada"
    assert AreaCaptures.list_episodes(%{"zone_id" => first.zone_id}) == [first]
    assert AreaCaptures.list_episodes(%{"camera_id" => "other"}) == []
    assert AreaCaptures.stats().open == 25
    assert first.zone_id in Enum.map(AreaCaptures.historical_options().zones, &elem(&1, 1))
  end

  test "one open episode per camera zone, closed episode permits reentry" do
    first = episode_fixture()
    attrs = episode_attrs(%{camera_id: first.camera_id, zone_id: first.zone_id})
    assert {:error, cs} = AreaCaptures.insert_episode(attrs)
    assert errors_on(cs).zone_id != []
    assert {:ok, closed} = AreaCaptures.close(first, DateTime.utc_now())
    assert closed.ended_at
    assert {:ok, second} = AreaCaptures.insert_episode(attrs)
    assert second.id != first.id
    assert AreaCaptures.open_episode(first.camera_id, first.zone_id).id == second.id
  end

  test "rejects oversized images, duplicate keys and invalid times" do
    assert {:error, _} = AreaCaptures.insert_episode(episode_attrs(%{width: 1281}))
    first = episode_fixture()

    assert {:error, _} =
             AreaCaptures.insert_episode(episode_attrs(%{episode_key: first.episode_key}))

    assert {:error, _} =
             AreaCaptures.insert_episode(
               episode_attrs(%{last_seen_at: DateTime.add(DateTime.utc_now(), -10)})
             )

    for id <- ["invalid", "0", "9999999999999999999999999", -1, nil],
        do: assert(AreaCaptures.get_episode(id) == nil)
  end
end
