defmodule Sentinel.Detection.Drawer do
  @moduledoc "Rasterizes labels once per detection result, then composites one cached overlay per frame."
  use Membrane.Filter

  def_input_pad(:input, accepted_format: %Membrane.RawVideo{pixel_format: :RGB})
  def_output_pad(:output, accepted_format: %Membrane.RawVideo{pixel_format: :RGB})

  def_options(capture_only: [spec: boolean(), default: false])

  @impl true
  def handle_init(_ctx, opts),
    do:
      {[],
       %{
         objects: nil,
         zones: nil,
         overlay: nil,
         format: nil,
         capture_marker: nil,
         capture_gap: 0,
         capture_only: Map.get(opts, :capture_only, false)
       }}

  @impl true
  def handle_stream_format(:input, format, _ctx, state) do
    {[stream_format: {:output, format}],
     %{
       objects: nil,
       zones: nil,
       overlay: nil,
       format: format,
       capture_marker: nil,
       capture_gap: 0,
       capture_only: Map.get(state, :capture_only, false)
     }}
  end

  @impl true
  def handle_buffer(:input, buffer, _ctx, state) do
    packet = Map.get(buffer.metadata, :area_capture)

    if skip_render?(state, packet) do
      {[buffer: {:output, buffer}], state}
    else
      objects = Map.get(buffer.metadata, :detected_objects, [])

      {payload, state} =
        render(buffer.payload, objects, Map.get(buffer.metadata, :detection_zones), state)

      state = capture(packet, payload, state)
      {[buffer: {:output, %{buffer | payload: payload}}], state}
    end
  end

  # The autonomous sink discards output; viewers still need every frame drawn.
  # Only successful writer admission advances the marker, so rejected frames retry.
  defp skip_render?(%{capture_only: true}, nil), do: true

  defp skip_render?(%{capture_only: true} = state, packet),
    do: capture_marker(packet) == state.capture_marker

  defp skip_render?(_, _), do: false

  defp capture_marker(packet),
    do: {packet.source, packet.revision, packet.epoch, packet.observation}

  defp capture(nil, _payload, state), do: state

  defp capture(packet, payload, state) do
    marker = capture_marker(packet)

    if marker == state.capture_marker do
      state
    else
      packet =
        packet |> Map.put(:payload, payload) |> Map.put(:epoch, {packet.epoch, state.capture_gap})

      case Sentinel.AreaCaptures.Writer.enqueue(packet) do
        :ok -> %{state | capture_marker: marker}
        {:error, _} -> %{state | capture_gap: state.capture_gap + 1}
      end
    end
  end

  @doc false
  def render(payload, objects, state),
    do: render(payload, objects, nil, Map.put_new(state, :zones, nil))

  def render(payload, [], zones, state) when zones == nil or zones == %{areas: []},
    do: {payload, %{state | objects: [], zones: zones, overlay: nil}}

  def render(payload, objects, %{areas: []} = zones, state) when objects == [],
    do: {payload, %{state | objects: [], zones: zones, overlay: nil}}

  def render(payload, objects, zones, state) do
    overlay =
      cond do
        state.objects == objects and state.zones == zones -> state.overlay
        true -> overlay(objects, zones, state.format)
      end

    {:ok, image} = Membrane.RawVideo.payload_to_image(payload, state.format)
    image = image |> Image.compose!(overlay, x: 0, y: 0) |> Image.split_alpha() |> elem(0)
    {:ok, output, _format} = Membrane.RawVideo.image_to_payload(image)
    {output, %{state | objects: objects, zones: zones, overlay: overlay}}
  end

  defp class_style(class) when class == 0, do: {"#5eead4", "Persona"}
  defp class_style(_class), do: {"#fbbf24", "Auto"}

  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  defp area_drawings(nil, _format), do: ""

  defp area_drawings(%{areas: areas}, format) do
    Enum.map_join(areas, fn %{zone: zone, state: status, counts: counts} ->
      {color, label} =
        case status do
          :occupied -> {"#5eead4", "Ocupada"}
          :empty -> {"#94a3b8", "Vacía"}
          :unavailable -> {"#fbbf24", "Sin datos"}
        end

      points =
        Enum.map_join(zone.vertices, " ", fn p ->
          "#{p["x"] * format.width},#{p["y"] * format.height}"
        end)

      x = zone.vertices |> Enum.map(&(&1["x"] * format.width)) |> Enum.min() |> max(0)
      y = zone.vertices |> Enum.map(&(&1["y"] * format.height)) |> Enum.min() |> max(0)

      count_text =
        Enum.map_join(Enum.sort(counts), " · ", fn {class, n} ->
          "#{elem(class_style(class), 1)}: #{n}"
        end)

      text = escape("#{zone.name} · #{label} #{count_text}")
      # SVG text is always escaped, including camera-local area names.
      ~s(<polygon points="#{points}" fill="#{color}" fill-opacity="0.15" stroke="#{color}" stroke-width="2"/><text x="#{min(x + 4, max(0, format.width - 160))}" y="#{min(y + 17, format.height - 3)}" font-family="sans-serif" font-size="12" font-weight="600" fill="white" stroke="#020617" stroke-width="3" paint-order="stroke">#{text}</text>)
    end)
  end

  defp overlay(objects, zones, format) do
    drawings =
      Enum.map_join(objects, fn object ->
        %{cx: cx, cy: cy, w: w, h: h} = object.bbox
        x = max(0, round(cx - w / 2))
        y = max(0, round(cy - h / 2))

        {color, label} = class_style(object.class_idx)

        text = "#{label} #{round(object.prob * 100)}%"
        label_width = min(format.width, 12 + String.length(text) * 7)
        label_x = min(x, format.width - label_width)
        label_y = max(0, y - 20)

        ~s(<rect x="#{x}" y="#{y}" width="#{w}" height="#{h}" fill="none" stroke="#{color}" stroke-width="2"/><rect x="#{label_x}" y="#{label_y}" width="#{label_width}" height="19" rx="3" fill="#{color}"/><text x="#{label_x + 5}" y="#{label_y + 13}" font-family="sans-serif" font-size="12" font-weight="600" fill="#020617">#{text}</text>)
      end)

    svg =
      ~s(<svg xmlns="http://www.w3.org/2000/svg" width="#{format.width}" height="#{format.height}">#{area_drawings(zones, format)}#{drawings}</svg>)

    # Materialize the cached raster so no SVG operation is re-evaluated for later frames.
    {:ok, overlay} = svg |> Image.from_svg!() |> Vix.Vips.Image.copy_memory()
    overlay
  end
end
