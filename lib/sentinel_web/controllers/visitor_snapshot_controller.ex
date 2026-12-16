defmodule SentinelWeb.VisitorSnapshotController do
  use SentinelWeb, :controller
  alias Sentinel.VisitorCounting
  alias Sentinel.VisitorCounting.Snapshots

  def show(conn, %{"event_id" => id}) do
    with %{snapshot_key: key} <- VisitorCounting.get_event(id),
         {:ok, body} <- Snapshots.read(key) do
      conn
      |> put_resp_content_type("image/jpeg")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, body)
    else
      nil ->
        send_resp(conn, 404, "Capture not found")

      {:error, reason} when reason in [:enoent, :unsafe_snapshot_path, :unsafe_media_path] ->
        send_resp(conn, 404, "Capture not found")

      {:error, _} ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("retry-after", "3")
        |> send_resp(503, "Capture temporarily unavailable")
    end
  end
end
