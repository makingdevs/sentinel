defmodule Sentinel.DetectionZones.Zone do
  @moduledoc "A bounded polygon and its selected detector classes."
  use Ecto.Schema
  import Ecto.Changeset
  alias Sentinel.DetectionZones.Geometry
  @primary_key {:id, :binary_id, autogenerate: true}
  embedded_schema do
    field :name, :string
    field :classes, {:array, :integer}, default: [0]
    field :confidence, :float, default: 0.5
    field :enabled, :boolean, default: true
    field :vertices, {:array, :map}, default: []
  end

  def changeset(zone, attrs) do
    zone
    |> cast(attrs, [:name, :classes, :confidence, :enabled, :vertices])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :classes, :confidence, :enabled, :vertices])
    |> validate_length(:name, min: 1, max: 60)
    |> validate_length(:classes, min: 1, max: 2)
    |> validate_subset(:classes, [0, 2])
    |> validate_number(:confidence, greater_than_or_equal_to: 0.35, less_than_or_equal_to: 1)
    |> validate_change(:classes, fn :classes, classes ->
      if Enum.uniq(classes) == classes, do: [], else: [classes: "clases repetidas"]
    end)
    |> validate_vertices()
  end

  defp validate_vertices(changeset) do
    case Geometry.normalize(get_field(changeset, :vertices)) do
      {:ok, vertices} ->
        put_change(changeset, :vertices, vertices)

      {:error, _} ->
        add_error(
          changeset,
          :vertices,
          "usa un polígono simple de 3–12 vértices distintos entre 0 y 1"
        )
    end
  end
end
