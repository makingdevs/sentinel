defmodule Sentinel.AreaCaptures.IntegrationTest do
  use Sentinel.DataCase, async: false
  import Sentinel.AreaCaptureFixtures
  alias Sentinel.AreaCaptures
  alias Sentinel.AreaCaptures.{Persistence, Source, Storage, Writer}
  alias Sentinel.Detection.{Drawer, Filter}

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} do
    previous = Application.get_env(:sentinel, :area_captures, [])

    Application.put_env(
      :sentinel,
      :area_captures,
      Keyword.put(previous, :root, Path.join(dir, "captures"))
    )

    Ecto.Adapters.SQL.Sandbox.allow(Sentinel.Repo, self(), Process.whereis(Writer))
    on_exit(fn -> Application.put_env(:sentinel, :area_captures, previous) end)
    :ok
  end

  test "filter tags the first fresh occupied overlay frame and writer stores it once" do
    packet = packet_fixture()
    area = hd(packet.areas)

    {[], filter} =
      Filter.handle_init(%{}, %Filter{
        camera_id: packet.camera_id,
        engine: "elixir",
        generation: "live"
      })

    format = %Membrane.RawVideo{
      width: 64,
      height: 64,
      framerate: {30, 1},
      aligned: true,
      pixel_format: :RGB
    }

    {_, filter} = Filter.handle_stream_format(:input, format, %{}, filter)
    object = %{class_idx: 0, prob: 0.9, bbox: %{cx: 30, cy: 30, w: 10, h: 20}}

    filter = %{
      filter
      | zones: %{revision: 1, zones: [area.zone]},
        result_at: System.monotonic_time(:millisecond),
        result_pts: 0,
        zone_results: [Map.delete(area, :episode_key)],
        objects: [object]
    }

    input = %Membrane.Buffer{payload: packet.payload, pts: 0}
    filter = %{filter | result_at: System.monotonic_time(:millisecond)}
    {actions, _} = Filter.handle_buffer(:input, input, %{}, filter)
    tagged = actions |> Keyword.fetch!(:buffer) |> elem(1)
    assert tagged.metadata.area_capture.camera_id == packet.camera_id
    {_, drawer} = Drawer.handle_init(%{}, %Drawer{capture_only: true})
    {_, drawer} = Drawer.handle_stream_format(:input, format, %{}, drawer)
    Phoenix.PubSub.subscribe(Sentinel.PubSub, "area_captures")
    {[buffer: {:output, annotated}], drawer} = Drawer.handle_buffer(:input, tagged, %{}, drawer)
    assert annotated.payload != input.payload
    assert_receive {:area_capture, :open, id}, 5_000
    _ = :sys.get_state(Process.whereis(Writer))
    episode = AreaCaptures.get_episode(id)
    {:ok, path} = Storage.path(episode.snapshot_key)
    assert {:ok, <<255, 216, _::binary>>} = File.read(path)
    {[buffer: {:output, duplicate}], drawer} = Drawer.handle_buffer(:input, tagged, %{}, drawer)
    assert duplicate.payload == tagged.payload
    owner = self()
    writer = Process.whereis(Writer)
    handler = {__MODULE__, make_ref()}

    :telemetry.attach(
      handler,
      [:sentinel, :repo, :query],
      fn _, _, metadata, _ ->
        if self() == writer and
             String.starts_with?(metadata.query, "SELECT pg_advisory_xact_lock"),
           do: send(owner, :fresh_frame_started)
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler) end)
    changed = put_in(tagged.metadata.area_capture.epoch, {99, 0})
    {[buffer: {:output, fresh}], _} = Drawer.handle_buffer(:input, changed, %{}, drawer)
    assert fresh.payload != tagged.payload
    assert_receive :fresh_frame_started, 5_000
    _ = :sys.get_state(Process.whereis(Writer))
    assert AreaCaptures.count_episodes() == 1
  end

  test "single conductor, secondary cannot claim until current owner releases" do
    camera = Ecto.UUID.generate()
    assert Source.claim(camera)
    owner = self()

    contender =
      start_supervised!(
        {Task,
         fn ->
           send(owner, {:secondary, Source.claim(camera)})

           receive do
             :takeover -> send(owner, {:takeover, Source.claim(camera)})
           end
         end}
      )

    assert_receive {:secondary, false}
    Registry.unregister(Sentinel.AreaCaptures.Registry, camera)
    send(contender, :takeover)
    assert_receive {:takeover, true}
  end

  test "concurrent openings converge on one JPEG and historical rename stays unchanged" do
    packet = packet_fixture()
    area = hd(packet.areas)

    results =
      1..2
      |> Task.async_stream(fn _ -> Persistence.process(packet, area, nil) end)
      |> Enum.to_list()

    assert Enum.all?(results, &match?({:ok, {:ok, _}}, &1))
    assert AreaCaptures.count_episodes() == 1
    renamed = put_in(area.zone.name, "Nuevo nombre")

    {:ok, {_, :seen, episode}} =
      Persistence.process(%{packet | revision: 2, observation: 2}, renamed, nil)

    assert episode.zone_name == "Acceso"
    assert episode.zone_revision == 1
    assert length(Path.wildcard(Path.join(Storage.root(), "*.jpg"))) == 1
  end
end
