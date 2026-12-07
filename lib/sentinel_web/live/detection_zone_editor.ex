defmodule SentinelWeb.DetectionZoneEditor do
  @moduledoc false
  alias Sentinel.DetectionZones
  alias Sentinel.DetectionZones.Zone

  def new(base) do
    %{
      base: base,
      entries: Enum.map(base.zones, &entry(&1.id, DetectionZones.zone_params(&1))),
      selected: nil,
      conflict?: false,
      message: "Configuración guardada · revisión #{base.revision}"
    }
  end

  def add(editor) when length(editor.entries) < 8 do
    key = Ecto.UUID.generate()

    item =
      entry(key, %{
        "name" => "Área #{length(editor.entries) + 1}",
        "classes" => [0],
        "confidence" => 0.5,
        "enabled" => true,
        "vertices" => []
      })

    %{editor | entries: editor.entries ++ [item], selected: key, message: "Borrador sin guardar"}
  end

  def add(editor), do: editor

  def update(editor, key, attrs) when is_map(attrs) do
    entries =
      Enum.map(editor.entries, fn item ->
        if item.key == key do
          attrs = normalize_classes(attrs)
          safe = if safe_attrs?(attrs), do: attrs, else: %{}

          params =
            Map.merge(item.params, Map.take(safe, ~w(name classes confidence enabled vertices)))

          entry(key, normalize_vertices(params))
        else
          item
        end
      end)

    %{editor | entries: entries, message: "Borrador sin guardar"}
  end

  def delete(editor, key),
    do: %{
      editor
      | entries: Enum.reject(editor.entries, &(&1.key == key)),
        selected: nil,
        message: "Borrador sin guardar"
    }

  def attrs(editor) do
    %{
      "revision" => to_string(editor.base.revision),
      "zones" => Enum.map(editor.entries, & &1.params)
    }
  end

  def overlay(editor) do
    Enum.map(editor.entries, fn item ->
      %{"id" => item.key, "name" => item.params["name"], "vertices" => item.params["vertices"]}
    end)
  end

  defp normalize_classes(%{"classes" => classes} = attrs)
       when is_list(classes) and length(classes) <= 3,
       do: Map.put(attrs, "classes", Enum.reject(classes, &(&1 == "")))

  defp normalize_classes(attrs), do: attrs

  defp scalar?(value),
    do: is_boolean(value) or is_number(value) or (is_binary(value) and byte_size(value) <= 240)

  defp safe_attrs?(attrs) do
    Enum.all?(attrs, fn
      {"vertices", points} when is_map(points) and map_size(points) <= 12 ->
        safe_points?(Map.values(points))

      {"vertices", points} when is_list(points) and length(points) <= 12 ->
        safe_points?(points)

      {"classes", classes} when is_list(classes) and length(classes) <= 2 ->
        Enum.all?(classes, &scalar?/1)

      {key, value} when key in ~w(name confidence enabled) ->
        scalar?(value)

      {key, _} when key in ~w(id _target) ->
        true

      _ ->
        false
    end)
  end

  defp safe_points?(points),
    do:
      Enum.all?(points, fn
        %{"x" => x, "y" => y} = p when map_size(p) == 2 -> scalar?(x) and scalar?(y)
        _ -> false
      end)

  defp entry(key, params) do
    changeset = Zone.changeset(%Zone{id: key}, Map.delete(params, "id"))

    %{
      key: key,
      params: params,
      form: Phoenix.Component.to_form(changeset, as: :zone, id: "zone-#{key}", action: :validate)
    }
  end

  defp normalize_vertices(%{"vertices" => vertices} = params)
       when is_map(vertices) and map_size(vertices) <= 12 do
    list =
      vertices
      |> Enum.sort_by(fn {key, _} -> index(key) end)
      |> Enum.map(fn {_, point} -> point end)

    normalize_vertices(Map.put(params, "vertices", list))
  end

  defp normalize_vertices(%{"vertices" => vertices} = params)
       when is_list(vertices) and length(vertices) <= 12 do
    points =
      Enum.map(vertices, fn
        %{"x" => x, "y" => y} = point when map_size(point) == 2 ->
          %{"x" => number(x), "y" => number(y)}

        other ->
          other
      end)

    Map.put(params, "vertices", points)
  end

  defp normalize_vertices(params), do: params

  defp index(key) do
    case Integer.parse(key) do
      {n, ""} -> n
      _ -> -1
    end
  end

  defp number(value) when is_binary(value) do
    case Float.parse(value) do
      {number, ""} -> number
      _ -> value
    end
  end

  defp number(value), do: value
end
