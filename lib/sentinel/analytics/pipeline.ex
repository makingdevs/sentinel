defmodule Sentinel.Analytics.Pipeline do
  @moduledoc "One RTSP decode/RGB/inference path serving independently configured crossing and area processors."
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
        send(state.owner, {:shared_error, self(), :unsupported_codec})
        {[terminate: :normal], state}

      track ->
        encoding = String.upcase(track.rtpmap.encoding)

        spec =
          get_child(:source)
          |> via_out(Pad.ref(:output, track.control_path))
          |> via_in(:input, auto_demand_size: 1)
          |> child(:ingress, %Sentinel.Analytics.MediaMeter{camera_id: state.camera_id})
          |> via_in(:input, auto_demand_size: 1)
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
            camera_id: if(state.zones, do: state.camera_id),
            quality: "secundaria",
            engine: state.engine,
            generation: state.generation,
            counting_rule: state.rule,
            zones: state.zones
          })
          |> via_in(:input, auto_demand_size: 1)
          |> child(:drawer, %Sentinel.Detection.Drawer{capture_only: true})
          |> via_in(:input, auto_demand_size: 1)
          |> child(:discard, Sentinel.AreaCaptures.Sink)

        {[spec: spec], state}
    end
  end

  def handle_child_notification({:detection_status, status}, :detector, _ctx, state) do
    send(state.owner, {:shared_status, self(), status})
    {[], state}
  end

  def handle_child_notification({:analytics_progress, count}, :detector, _ctx, state) do
    send(state.owner, {:shared_progress, self(), :crossings, count})
    {[], state}
  end

  def handle_child_notification(:area_progress, :detector, _ctx, state) do
    send(state.owner, {:shared_progress, self(), :areas, 0})
    {[], state}
  end

  def handle_child_notification(_, _, _, state), do: {[], state}

  @impl true
  def handle_info({:analytics_config, %{rule: rule, zones: zones}}, ctx, state) do
    actions =
      if Map.has_key?(ctx.children, :detector),
        do: [notify_child: {:detector, {:analytics_config, state.camera_id, rule, zones}}],
        else: []

    {actions, %{state | rule: rule, zones: zones}}
  end

  @impl true
  def handle_element_end_of_stream(:discard, :input, _ctx, state),
    do: {[terminate: :normal], state}
end
