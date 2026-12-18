defmodule Chronos.FloorReference do
  @moduledoc """
  A local raster floor reference with a measured scale. It is presentation data:
  it does not create obstructions or change the experiment bounds.
  """

  alias Chronos.SceneEdit

  @max_bytes 256 * 1024
  @max_dimension 1536
  @fields ~w(mime image pixel_a pixel_b distance_m anchor_m)
  @jpeg_frames [0xC0, 0xC1, 0xC2]
  @png <<137, 80, 78, 71, 13, 10, 26, 10>>

  @enforce_keys [:document, :bounds, :dimensions]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          document: map(),
          bounds: map(),
          dimensions: {pos_integer(), pos_integer()}
        }

  def max_bytes, do: @max_bytes
  def max_dimension, do: @max_dimension

  def load(%{"mime" => mime, "image" => image} = doc)
      when mime in ["image/png", "image/jpeg"] and is_binary(image) and
             byte_size(image) <= 4 * div(@max_bytes + 2, 3) do
    with true <- Enum.sort(Map.keys(doc)) == Enum.sort(@fields),
         {:ok, bytes} when byte_size(bytes) <= @max_bytes <- Base.decode64(image),
         {:ok, {width, height}} <- dimensions(bytes, mime),
         true <- width in 1..@max_dimension and height in 1..@max_dimension,
         {:ok, {left, bottom, right, top}} <- calibrate(doc, width, height) do
      {:ok,
       %__MODULE__{
         document: doc,
         bounds: %{min: {left, bottom}, max: {right, top}},
         dimensions: {width, height}
       }}
    else
      _ -> {:error, :floor_reference}
    end
  end

  def load(_), do: {:error, :floor_reference}

  def presentation(%__MODULE__{} = reference) do
    %{min: {left, bottom}, max: {right, top}} = reference.bounds
    %{"mime" => mime, "image" => image} = reference.document

    %{
      url: "data:" <> mime <> ";base64," <> image,
      left: left,
      bottom: bottom,
      right: right,
      top: top
    }
  end

  defp calibrate(
         %{
           "pixel_a" => [ax, ay],
           "pixel_b" => [bx, by],
           "distance_m" => distance,
           "anchor_m" => [x, y]
         },
         width,
         height
       )
       when is_number(ax) and is_number(ay) and is_number(bx) and is_number(by) and
              is_number(distance) and distance >= 0.01 and distance <= 10 and
              ax >= 0 and ax <= width and bx >= 0 and bx <= width and
              ay >= 0 and ay <= height and by >= 0 and by <= height do
    pixels = :math.sqrt((bx - ax) ** 2 + (by - ay) ** 2)

    if pixels >= 1 and SceneEdit.in_range?(x) and SceneEdit.in_range?(y) do
      scale = distance / pixels
      extent_x = width * scale
      extent_y = height * scale

      if max(extent_x, extent_y) <= 20 do
        left = x - ax * scale
        top = y + ay * scale
        {:ok, {left, top - extent_y, left + extent_x, top}}
      else
        :error
      end
    else
      :error
    end
  end

  defp calibrate(_doc, _width, _height), do: :error

  defp dimensions(
         <<@png, 13::32, "IHDR", width::32, height::32, format::binary-size(5), crc::32,
           rest::binary>>,
         "image/png"
       ) do
    crc_ok? = :erlang.crc32(<<"IHDR", width::32, height::32, format::binary>>) == crc

    if crc_ok? and png_chunks?(rest, false, 0), do: {:ok, {width, height}}, else: :error
  end

  defp dimensions(<<255, 216, rest::binary>> = jpeg, "image/jpeg") do
    if byte_size(jpeg) >= 4 and binary_part(jpeg, byte_size(jpeg) - 2, 2) == <<255, 217>>,
      do: jpeg_dimensions(rest, nil, 0),
      else: :error
  end

  defp dimensions(_bytes, _mime), do: :error

  defp png_chunks?(<<0::32, "IEND", 0xAE426082::32>>, data?, _count), do: data?

  defp png_chunks?(<<length::32, type::binary-size(4), rest::binary>>, data?, count)
       when count < 512 and byte_size(rest) >= length + 4 do
    <<value::binary-size(^length), crc::32, remaining::binary>> = rest

    type not in ["IHDR", "IEND", "acTL", "fcTL", "fdAT"] and
      :erlang.crc32(<<type::binary, value::binary>>) == crc and
      png_chunks?(remaining, data? or (type == "IDAT" and length > 0), count + 1)
  end

  defp png_chunks?(_bytes, _data?, _count), do: false

  defp jpeg_dimensions(<<255, 255, rest::binary>>, dimensions, count) when count < 512,
    do: jpeg_dimensions(<<255, rest::binary>>, dimensions, count + 1)

  defp jpeg_dimensions(<<255, marker, length::16, rest::binary>>, dimensions, count)
       when length >= 2 and count < 512 and byte_size(rest) >= length - 2 do
    segment_size = length - 2
    <<segment::binary-size(^segment_size), remaining::binary>> = rest

    case {marker, segment, dimensions} do
      {frame, <<8, height::16, width::16, _::binary>>, nil} when frame in @jpeg_frames ->
        jpeg_dimensions(remaining, {width, height}, count + 1)

      {frame, _, _} when frame in @jpeg_frames ->
        :error

      {0xDA, _, {_, _} = found} when byte_size(remaining) > 2 ->
        {:ok, found}

      {0xDA, _, nil} ->
        :error

      _ ->
        jpeg_dimensions(remaining, dimensions, count + 1)
    end
  end

  defp jpeg_dimensions(_bytes, _dimensions, _count), do: :error
end
