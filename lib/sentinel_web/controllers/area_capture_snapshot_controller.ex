defmodule SentinelWeb.AreaCaptureSnapshotController do
  use SentinelWeb, :controller
  alias Sentinel.AreaCaptures
  alias Sentinel.AreaCaptures.Storage

  def show(conn, %{"id" => id}) do
    with %{snapshot_key: key} <- AreaCaptures.get_episode(id),
         {:ok, path} <- Storage.path(key),
         {:ok, %{type: :regular}} <- File.lstat(path) do
      conn
      |> put_resp_content_type("image/jpeg")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_file(200, path)
    else
      _ -> send_resp(conn, 404, "Capture not found")
    end
  end
end
