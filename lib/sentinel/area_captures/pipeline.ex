defmodule Sentinel.AreaCaptures.Pipeline do
  @moduledoc "Autonomous RTSP area detection and annotated capture, without HLS or viewer lifetime."
  use Membrane.Pipeline
  alias Sentinel.Monitoring.RTSPSource

  def start(options), do: Membrane.Pipeline.start_link(__MODULE__, options)
  def stop(pid), do: Membrane.Pipeline.terminate(pid, force?: true, timeout: 2_000)

  @impl true
  def handle_init(_ctx, options), do: {[spec: RTSPSource.spec(options.source_url)], options}

  @impl true
  def handle_child_notification({:set_up_tracks, tracks}, :source, _ctx, state) do
    case RTSPSource.video_track(tracks) do
      nil ->
        send(state.owner, {:area_error, self(), :unsupported_codec})
        {[terminate: :normal], state}

      track ->
        encoding = String.upcase(track.rtpmap.encoding)

        spec =
          get_child(:source)
          |> via_out(Pad.ref(:output, track.control_path))
          |> child(:parser, RTSPSource.parser(encoding))
          |> child(:decoder, RTSPSource.decoder(encoding))
          |> via_in(:input, auto_demand_size: 1)
          |> child(:rgb, %Membrane.FFmpeg.SWScale.Converter{format: :RGB, output_width: 640})
          |> via_in(:input, auto_demand_size: 1)
          |> child(:latest, %Sentinel.Detection.LatestFrame{
            engine: state.engine,
            generation: state.generation
          })
          |> via_in(:input, auto_demand_size: 1)
          |> child(:detector, %Sentinel.Detection.Filter{
            camera_id: state.camera_id,
            quality: "secundaria",
            zones: state.zones,
            engine: state.engine,
            generation: state.generation
          })
          |> via_in(:input, auto_demand_size: 1)
          |> child(:drawer, %Sentinel.Detection.Drawer{capture_only: true})
          |> via_in(:input, auto_demand_size: 1)
          |> child(:discard, Sentinel.AreaCaptures.Sink)

        {[spec: spec], state}
    end
  end

  def handle_child_notification({:detection_status, status}, :detector, _ctx, state) do
    send(state.owner, {:area_status, self(), status})
    {[], state}
  end

  def handle_child_notification(:area_progress, :detector, _ctx, state) do
    send(state.owner, {:area_progress, self()})
    {[], state}
  end

  def handle_child_notification(_, _, _, state), do: {[], state}

  @impl true
  def handle_element_end_of_stream(:discard, :input, _ctx, state),
    do: {[terminate: :normal], state}

  def handle_element_end_of_stream(_, _, _, state), do: {[], state}
end
