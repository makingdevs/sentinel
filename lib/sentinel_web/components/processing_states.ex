defmodule SentinelWeb.ProcessingStates do
  @moduledoc "Shared catalog and dashboard processing state labels and accents."
  def all do
    [
      {:active, "Procesando", "border-emerald-400/40 text-emerald-300"},
      {:saturated, "Saturadas", "border-amber-400/40 text-amber-300"},
      {:error, "Sin conexión", "border-rose-400/40 text-rose-300"},
      {:capacity, "Sin capacidad", "border-orange-400/40 text-orange-300"},
      {:loading, "Conectando", "border-sky-400/40 text-sky-300"},
      {:pending, "Pendientes", "border-slate-400/40 text-slate-300"}
    ]
  end
end
