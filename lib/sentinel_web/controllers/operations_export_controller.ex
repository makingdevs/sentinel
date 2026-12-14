defmodule SentinelWeb.OperationsExportController do
  use SentinelWeb, :controller
  alias Sentinel.OperationalReports
  alias Sentinel.OperationalReports.CSV

  def show(conn, params) do
    case OperationalReports.report(params) do
      {:ok, report} ->
        conn
        |> put_resp_content_type("text/csv", "utf-8")
        |> put_resp_header("content-disposition", "attachment; filename=operaciones.csv")
        |> put_resp_header("cache-control", "no-store")
        |> send_resp(200, CSV.encode(report))

      {:error, %Ecto.Changeset{}} ->
        send_resp(conn, 422, "Filtros inválidos; máximo 93 días")

      {:error, _} ->
        send_resp(conn, 503, "Reporte no disponible; vuelve a intentar")
    end
  end
end
