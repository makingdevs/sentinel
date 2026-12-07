# Synthetic geometry/overlay cost only. No capture or detector is started.
# mix run --no-start scripts/benchmark_detection_zones.exs
Application.ensure_all_started(:image)
alias Sentinel.DetectionZones.{Evaluator, Zone}
alias Sentinel.Detection.Drawer

format = %Membrane.RawVideo{
  width: 640,
  height: 480,
  framerate: {25, 1},
  pixel_format: :RGB,
  aligned: true
}

payload = :binary.copy(<<0, 0, 0>>, 640 * 480)

vertices =
  for i <- 0..11 do
    angle = i * 2 * :math.pi() / 12
    %{"x" => 0.5 + 0.4 * :math.cos(angle), "y" => 0.5 + 0.4 * :math.sin(angle)}
  end

objects =
  for i <- 0..99,
      do: %{
        class_idx: rem(i, 2) * 2,
        prob: 0.9,
        bbox: %{cx: 32 + rem(i * 37, 570), cy: 25 + rem(i * 23, 420), w: 15, h: 20}
      }

for count <- [1, 4, 8] do
  zones =
    for i <- 1..count,
        do: %Zone{id: to_string(i), name: "Área #{i}", classes: [0, 2], vertices: vertices}

  {_, state} = Drawer.handle_stream_format(:input, format, %{}, %{})

  metadata = %{
    revision: 1,
    generation: "bench",
    areas: Evaluator.evaluate(zones, objects, 640, 480)
  }

  {_, state} = Drawer.render(payload, objects, metadata, state)

  {geometry_us, _} =
    :timer.tc(fn -> for _ <- 1..1000, do: Evaluator.evaluate(zones, objects, 640, 480) end)

  {cpu_before, _} = :erlang.statistics(:runtime)

  {uncached_us, state} =
    :timer.tc(fn ->
      Enum.reduce(1..20, state, fn revision, state ->
        {_, state} = Drawer.render(payload, objects, %{metadata | revision: revision}, state)
        state
      end)
    end)

  {cached_us, _} =
    :timer.tc(fn -> for _ <- 1..100, do: Drawer.render(payload, objects, state.zones, state) end)

  {cpu_after, _} = :erlang.statistics(:runtime)
  {rss, _} = System.cmd("ps", ["-o", "rss=", "-p", System.pid()])

  IO.puts(
    Jason.encode!(%{
      areas: count,
      vertices_per_area: 12,
      detections: 100,
      geometry_us_per_sample: geometry_us / 1000,
      rebuild_and_compose_ms: uncached_us / 20000,
      cached_compose_ms: cached_us / 100_000,
      beam_cpu_ms: cpu_after - cpu_before,
      rss_kib: String.trim(rss),
      beam_memory_bytes: :erlang.memory(:total),
      detector_calls: 0
    })
  )
end
