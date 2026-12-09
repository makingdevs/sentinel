# Isolated component benchmark: no Phoenix endpoint, detector, Repo or camera starts.
# MIX_ENV=prod elixir -pa "_build/dev/lib/*/ebin" scripts/benchmark_area_drawer.exs
# Reuses compiled dependency/native libraries, but compiles the measured module
# in this isolated VM. This is not an end-to-end or live-camera CPU benchmark.
if System.get_env("MIX_ENV") != "prod", do: raise("Run with MIX_ENV=prod")
Application.ensure_all_started(:image)
Code.compile_file("lib/sentinel/detection/drawer.ex")
alias Sentinel.Detection.Drawer

format = %Membrane.RawVideo{
  width: 640,
  height: 480,
  framerate: {25, 1},
  pixel_format: :RGB,
  aligned: true
}

payload = :binary.copy(<<20, 30, 40>>, 640 * 480)
objects = [%{class_idx: 0, prob: 0.9, bbox: %{cx: 320, cy: 240, w: 80, h: 160}}]
packet = %{source: self(), revision: 1, epoch: 0, observation: 1}

buffer = %Membrane.Buffer{
  payload: payload,
  metadata: %{detected_objects: objects, area_capture: packet}
}

marker = {packet.source, packet.revision, packet.epoch, packet.observation}

for capture_only <- [false, true] do
  {_, state} = Drawer.handle_init(%{}, %{capture_only: capture_only})
  {_, state} = Drawer.handle_stream_format(:input, format, %{}, state)
  state = %{state | capture_marker: marker}
  {_, state} = Drawer.handle_buffer(:input, buffer, %{}, state)

  trials =
    for _ <- 1..5 do
      {us, _} =
        :timer.tc(fn ->
          Enum.reduce(1..500, state, fn _, state ->
            {_, state} = Drawer.handle_buffer(:input, buffer, %{}, state)
            state
          end)
        end)

      us / 500
    end

  IO.puts(
    Jason.encode!(%{
      capture_only: capture_only,
      frames_per_trial: 500,
      trials: 5,
      median_us_per_duplicate_frame: trials |> Enum.sort() |> Enum.at(2)
    })
  )
end
