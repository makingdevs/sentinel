defmodule Sentinel.DetectionZones.Geometry do
  @moduledoc "Simple normalized polygons. Border inclusion uses a 1e-9 cross-product tolerance."
  @epsilon 1.0e-9
  def normalize(vertices) when is_list(vertices) and length(vertices) in 3..13 do
    with true <- Enum.all?(vertices, &valid_point?/1),
         vertices = unclose(vertices),
         true <- length(vertices) in 3..12,
         true <- length(Enum.uniq(vertices)) == length(vertices),
         true <- abs(area(vertices)) > @epsilon,
         false <- self_intersects?(vertices) do
      {:ok, vertices}
    else
      _ -> {:error, :invalid_polygon}
    end
  end

  def normalize(_), do: {:error, :invalid_polygon}

  defp valid_point?(%{"x" => x, "y" => y} = point)
       when map_size(point) == 2 and is_number(x) and is_number(y),
       do: x >= 0 and x <= 1 and y >= 0 and y <= 1

  defp valid_point?(_), do: false

  defp unclose(vertices) do
    if hd(vertices) == List.last(vertices), do: Enum.drop(vertices, -1), else: vertices
  end

  defp edges(vertices), do: Enum.zip(vertices, tl(vertices) ++ [hd(vertices)])

  defp area(vertices) do
    Enum.reduce(edges(vertices), 0, fn {a, b}, sum -> sum + a["x"] * b["y"] - b["x"] * a["y"] end) /
      2
  end

  defp cross(a, b, p),
    do: (b["x"] - a["x"]) * (p["y"] - a["y"]) - (b["y"] - a["y"]) * (p["x"] - a["x"])

  defp on_segment?(a, b, p) do
    abs(cross(a, b, p)) <= @epsilon and
      p["x"] >= min(a["x"], b["x"]) - @epsilon and
      p["x"] <= max(a["x"], b["x"]) + @epsilon and
      p["y"] >= min(a["y"], b["y"]) - @epsilon and
      p["y"] <= max(a["y"], b["y"]) + @epsilon
  end

  defp intersects?(a, b, c, d) do
    (cross(a, b, c) * cross(a, b, d) < 0 and cross(c, d, a) * cross(c, d, b) < 0) or
      on_segment?(a, b, c) or on_segment?(a, b, d) or on_segment?(c, d, a) or on_segment?(c, d, b)
  end

  defp self_intersects?(vertices) do
    indexed = vertices |> edges() |> Enum.with_index()
    count = length(vertices)

    Enum.any?(indexed, fn {{a, b}, i} ->
      Enum.any?(indexed, fn {{c, d}, j} ->
        cond do
          j <= i -> false
          j == i + 1 -> on_segment?(a, b, d) or on_segment?(c, d, a)
          i == 0 and j == count - 1 -> on_segment?(a, b, c) or on_segment?(c, d, b)
          true -> intersects?(a, b, c, d)
        end
      end)
    end)
  end

  def contains?(vertices, x, y) do
    point = %{"x" => x, "y" => y}
    edges = edges(vertices)

    Enum.any?(edges, fn {a, b} -> on_segment?(a, b, point) end) or
      Enum.reduce(edges, false, fn {a, b}, inside ->
        crosses = a["y"] > y != b["y"] > y

        if crosses and x < (b["x"] - a["x"]) * (y - a["y"]) / (b["y"] - a["y"]) + a["x"],
          do: !inside,
          else: inside
      end)
  end
end
