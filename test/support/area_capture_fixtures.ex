defmodule Sentinel.AreaCaptureFixtures do
  alias Sentinel.AreaCaptures

  def episode_attrs(attrs \\ %{}) do
    now = DateTime.utc_now()

    Map.merge(
      %{
        camera_id: "historic-camera",
        zone_id: Ecto.UUID.generate(),
        zone_name: "Entrada",
        zone_revision: 1,
        episode_key: Ecto.UUID.generate(),
        started_at: now,
        last_seen_at: now,
        snapshot_key: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower) <> ".jpg",
        width: 8,
        height: 8,
        byte_size: 100,
        quality: "secundaria",
        engine: "elixir",
        generation: "test",
        counts: %{"0" => 1}
      },
      attrs
    )
  end

  def episode_fixture(attrs \\ %{}) do
    {:ok, episode} = attrs |> episode_attrs() |> AreaCaptures.insert_episode()
    episode
  end

  def image_fixture(episode, attrs \\ %{}) do
    defaults =
      episode
      |> Map.from_struct()
      |> Map.take([:width, :height, :byte_size, :quality, :engine, :generation, :counts])

    {:ok, image} =
      AreaCaptures.insert_image(
        Map.merge(
          Map.merge(defaults, %{
            episode_id: episode.id,
            capture_key: Base.encode16(:crypto.strong_rand_bytes(32), case: :lower),
            snapshot_key: Sentinel.AreaCaptures.Storage.new_key(),
            captured_at: DateTime.utc_now()
          }),
          attrs
        )
      )

    image
  end

  def packet_fixture(attrs \\ %{}) do
    zone = %Sentinel.DetectionZones.Zone{
      id: Ecto.UUID.generate(),
      name: "Acceso",
      vertices: [
        %{"x" => 0.1, "y" => 0.1},
        %{"x" => 0.9, "y" => 0.1},
        %{"x" => 0.9, "y" => 0.9}
      ],
      classes: [0]
    }

    Map.merge(
      %{
        camera_id: Ecto.UUID.generate(),
        source: self(),
        quality: "secundaria",
        engine: "elixir",
        generation: "test",
        revision: 1,
        epoch: 0,
        observation: 1,
        observed_at: 0,
        at: DateTime.utc_now(),
        width: 64,
        height: 64,
        payload: :binary.copy(<<20, 30, 40>>, 64 * 64),
        areas: [
          %{zone: zone, state: :occupied, counts: %{0 => 1}, episode_key: Ecto.UUID.generate()}
        ]
      },
      attrs
    )
  end

  def enabled_area_fixture(camera_id, processing \\ %{}) do
    base = Sentinel.DetectionZones.get_zone_set(camera_id)

    {:ok, _} =
      Sentinel.DetectionZones.save_zone_set(camera_id, base, %{
        "revision" => to_string(base.revision),
        "zones" => [
          %{
            "name" => "Acceso",
            "classes" => [0],
            "confidence" => 0.5,
            "enabled" => true,
            "vertices" => [
              %{"x" => 0.1, "y" => 0.1},
              %{"x" => 0.9, "y" => 0.1},
              %{"x" => 0.9, "y" => 0.9}
            ]
          }
        ]
      })

    {:ok, set} =
      Sentinel.DetectionZones.configure_capture(
        camera_id,
        Map.merge(%{capture_enabled: true, capture_engine: "elixir"}, processing)
      )

    set
  end
end
