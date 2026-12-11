defmodule Sentinel.ActivityQueryTest do
  use Sentinel.DataCase, async: true
  alias Sentinel.{Activity, Repo}
  alias Sentinel.Activity.Query
  alias Sentinel.VisitorCounting.PassageEvent

  test "representative aggregate remains one bounded read with existing indexes" do
    at = ~U[2026-11-19 06:00:00.000000Z]

    rows =
      for n <- 1..5000 do
        %{
          camera_id: "volume-#{rem(n, 50)}",
          rule_revision: 1,
          crossed_at: DateTime.add(at, rem(n * 17, 86_400)),
          direction: if(rem(n, 2) == 0, do: "entry", else: "exit"),
          tracking_session_id: "volume",
          track_id: n,
          crossing_number: 1,
          confidence: 0.9,
          bbox: %{},
          snapshot_key: "volume-#{n}",
          dedupe_key: "volume-#{n}",
          inserted_at: at
        }
      end

    Repo.insert_all(PassageEvent, rows)

    episode_rows =
      for _ <- 1..200 do
        Sentinel.AreaCaptureFixtures.episode_attrs(%{started_at: at, last_seen_at: at})
        |> Map.merge(%{inserted_at: at, updated_at: at})
      end

    {200, episodes} =
      Repo.insert_all(Sentinel.AreaCaptures.Episode, episode_rows, returning: [:id])

    images =
      for ep <- episodes, n <- 1..5 do
        %{
          episode_id: ep.id,
          capture_key: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower),
          snapshot_key: Sentinel.AreaCaptures.Storage.new_key(),
          captured_at: DateTime.add(at, n * 60),
          width: 8,
          height: 8,
          byte_size: 100,
          quality: "secundaria",
          engine: "elixir",
          generation: "volume",
          counts: %{"0" => 1},
          inserted_at: at,
          updated_at: at
        }
      end

    Repo.insert_all(Sentinel.AreaCaptures.Image, images)
    owner = self()
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:sentinel, :repo, :query],
      fn _, _, metadata, pid ->
        if self() == pid, do: send(pid, {:query, metadata.query})
      end,
      owner
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    assert {:ok, data} = Activity.daily_summary(~D[2026-11-19], as_of: ~U[2026-11-20 06:00:00Z])
    assert_receive {:query, sql}
    assert sql =~ "WITH crossings"
    refute_receive {:query, _}
    assert data["totals"]["crossings"] == 5000
    assert length(data["bins"]) == 24
    assert length(data["cameras"]) == 20
    assert length(data["crossing_samples"]) == 6
    assert length(data["area_samples"]) == 6
    assert data["totals"]["captures"] == 1200
    assert data["totals"]["episodes"] == 200
    params = [DateTime.to_naive(at), ~N[2026-11-20 06:00:00], "", 0]
    plan = Repo.query!("EXPLAIN (ANALYZE, BUFFERS) " <> Query.sql(), params)

    IO.puts(
      "ACTIVITY EXPLAIN (5000 crossings / 200 episodes / 1000 additional images, sandbox rollback):"
    )

    Enum.each(plan.rows, fn [line] -> IO.puts(line) end)
  end
end
