defmodule Sentinel.MediaStorageFixtures do
  @moduledoc false

  def s3_options(name) do
    [
      backend: :s3,
      region: "us-east-1",
      bucket: "sentinel.test",
      s3_prefix: "test",
      credentials: [access_key_id: "test", secret_access_key: "test"],
      req_options: [plug: {Req.Test, name}, retry: false]
    ]
  end

  def stub_s3(name) do
    table = :ets.new(:media_objects, [:set, :public])
    Req.Test.stub(name, fn conn -> handle(conn, table) end)
    table
  end

  defp handle(conn, table) do
    [_bucket | parts] = conn.path_info
    key = Enum.join(parts, "/")

    case conn.method do
      "PUT" ->
        {:ok, body, conn} = Plug.Conn.read_body(conn, length: 40_000_000)

        if Plug.Conn.get_req_header(conn, "if-none-match") == ["*"] and :ets.member(table, key) do
          Plug.Conn.send_resp(conn, 412, "")
        else
          :ets.insert(table, {key, body})
          Plug.Conn.send_resp(conn, 200, "")
        end

      "GET" when key == "" ->
        list(conn, table)

      "GET" ->
        case :ets.lookup(table, key) do
          [{_, body}] -> Plug.Conn.send_resp(conn, 200, body)
          [] -> Plug.Conn.send_resp(conn, 404, "<Error><Code>NoSuchKey</Code></Error>")
        end

      "DELETE" ->
        :ets.delete(table, key)
        Plug.Conn.send_resp(conn, 204, "")
    end
  end

  defp list(conn, table) do
    conn = Plug.Conn.fetch_query_params(conn)
    prefix = conn.query_params["prefix"] || ""

    cursor =
      case conn.query_params["continuation-token"] do
        nil -> ""
        value -> Base.url_decode64!(value, padding: false)
      end

    size = String.to_integer(conn.query_params["max-keys"] || "100")

    objects =
      :ets.tab2list(table)
      |> Enum.filter(fn {key, _} -> String.starts_with?(key, prefix) and key > cursor end)
      |> Enum.sort()
      |> Enum.take(size + 1)

    page = Enum.take(objects, size)
    truncated? = length(objects) > size

    next =
      if truncated?,
        do:
          "<NextContinuationToken>#{Base.url_encode64(elem(List.last(page), 0), padding: false)}</NextContinuationToken>",
        else: ""

    contents =
      Enum.map_join(page, fn {key, body} ->
        "<Contents><Key>#{URI.encode(key)}</Key><Size>#{byte_size(body)}</Size><LastModified>2026-12-14T00:00:00Z</LastModified></Contents>"
      end)

    Plug.Conn.send_resp(
      conn,
      200,
      "<ListBucketResult><IsTruncated>#{truncated?}</IsTruncated>#{next}#{contents}</ListBucketResult>"
    )
  end
end
