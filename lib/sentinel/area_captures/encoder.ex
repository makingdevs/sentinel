defmodule Sentinel.AreaCaptures.Encoder do
  @moduledoc "Encodes an already annotated RGB frame only outside Membrane callbacks."
  def encode(%{width: w, height: h, payload: rgb})
      when w in 1..1280 and h in 1..1280 and byte_size(rgb) == w * h * 3 do
    format = %Membrane.RawVideo{
      width: w,
      height: h,
      framerate: {0, 1},
      pixel_format: :RGB,
      aligned: true
    }

    with {:ok, image} <- Membrane.RawVideo.payload_to_image(rgb, format),
         {:ok, jpeg} <- Image.write(image, :memory, suffix: ".jpg", quality: 85) do
      if byte_size(jpeg) <= 8_388_608, do: {:ok, jpeg}, else: {:error, :oversized}
    end
  end

  def encode(_), do: {:error, :invalid_frame}
end
