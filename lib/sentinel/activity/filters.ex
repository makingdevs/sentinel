defmodule Sentinel.Activity.Filters do
  @moduledoc "Validated calendar selection for the versioned daily activity contract."
  use Ecto.Schema
  import Ecto.Changeset
  alias Sentinel.LocalTime
  @primary_key false
  embedded_schema do
    field :day, :date
    field :branch_id, :string, default: ""
    field :camera_id, :string, default: ""
    field :camera_page, :integer, default: 1
  end

  @doc "Advances an implicit day at midnight; an explicit URL day remains fixed."
  def rollover(nil, _params, _now), do: nil

  def rollover(filters, params, now) do
    if Map.has_key?(params, "day"), do: filters, else: %{filters | day: LocalTime.date(now)}
  end

  def changeset(attrs, now \\ DateTime.utc_now()) do
    %__MODULE__{day: LocalTime.date(now)}
    |> cast(attrs, [:day, :branch_id, :camera_id, :camera_page], empty_values: [])
    |> validate_required([:day, :camera_page])
    |> validate_camera_type()
    |> validate_branch_type()
    |> validate_length(:branch_id, max: 20)
    |> validate_format(:branch_id, ~r/\A[0-9]*\z/)
    |> validate_number(:camera_page, greater_than: 0, less_than_or_equal_to: 10_000)
    |> validate_length(:camera_id, max: 128)
    |> validate_format(:camera_id, ~r/\A[a-zA-Z0-9_.-]*\z/)
    |> validate_change(:day, fn :day, day ->
      if Date.compare(day, LocalTime.date(now)) == :gt or day.year < 1,
        do: [day: "elige una fecha válida hasta hoy"],
        else: []
    end)
  end

  defp validate_branch_type(cs) do
    if is_binary(get_field(cs, :branch_id)),
      do: cs,
      else: add_error(cs, :branch_id, "selección inválida")
  end

  defp validate_camera_type(changeset) do
    if is_binary(get_field(changeset, :camera_id)),
      do: changeset,
      else: add_error(changeset, :camera_id, "debe ser un identificador o vacío")
  end
end
