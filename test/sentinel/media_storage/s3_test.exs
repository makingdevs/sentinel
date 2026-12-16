defmodule Sentinel.MediaStorage.S3Test do
  use ExUnit.Case, async: true
  alias Sentinel.MediaStorage

  setup do
    %{
      key: String.duplicate("a", 64) <> ".jpg",
      options: [
        backend: :s3,
        bucket: "sentinel.test",
        region: "us-east-1",
        s3_prefix: "test",
        credentials: [access_key_id: "test-key", secret_access_key: "test-secret"],
        req_options: [plug: {Req.Test, __MODULE__}, retry: false]
      ]
    }
  end

  test "signs private requests and preserves exact bytes", %{key: key, options: options} do
    Req.Test.stub(__MODULE__, fn conn ->
      assert conn.host == "s3.us-east-1.amazonaws.com"
      assert conn.request_path == "/sentinel.test/test/area-captures/#{key}"
      assert ["AWS4-HMAC-SHA256 " <> _] = Plug.Conn.get_req_header(conn, "authorization")

      case conn.method do
        "PUT" ->
          assert Plug.Conn.get_req_header(conn, "if-none-match") == ["*"]
          assert {:ok, <<0, 255, 1>>, conn} = Plug.Conn.read_body(conn)
          Plug.Conn.send_resp(conn, 200, "")

        "GET" ->
          Plug.Conn.send_resp(conn, 200, <<0, 255, 1>>)

        "DELETE" ->
          Plug.Conn.send_resp(conn, 204, "")
      end
    end)

    assert :ok = MediaStorage.write(:area_captures, key, <<0, 255, 1>>, options)
    assert {:ok, <<0, 255, 1>>} = MediaStorage.read(:area_captures, key, options)
    assert :ok = MediaStorage.delete(:area_captures, key, options)
  end

  test "distinguishes missing key, missing bucket, access failures and transport", %{
    key: key,
    options: options
  } do
    for {status, body, reason} <- [
          {404, "<Error><Code>NoSuchKey</Code></Error>", :enoent},
          {404, "<Error><Code>NoSuchBucket</Code></Error>", :unavailable},
          {403, "secret details", :access_denied},
          {503, "outage", :unavailable},
          {301, "redirect", :unavailable}
        ] do
      Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, status, body))
      assert {:error, ^reason} = MediaStorage.read(:visitor_snapshots, key, options)
    end

    Req.Test.stub(__MODULE__, &Req.Test.transport_error(&1, :timeout))
    assert {:error, :unavailable} = MediaStorage.read(:visitor_snapshots, key, options)
  end

  test "never overwrites a snapshot with different content", %{key: key, options: options} do
    Req.Test.stub(__MODULE__, fn conn ->
      case conn.method do
        "PUT" -> Plug.Conn.send_resp(conn, 412, "")
        "GET" -> Plug.Conn.send_resp(conn, 200, "original")
      end
    end)

    assert :ok = MediaStorage.write(:area_captures, key, "original", options)

    assert {:error, :integrity_mismatch} =
             MediaStorage.write(:area_captures, key, "changed", options)
  end

  test "confirms missing objects under prefix-restricted permissions", %{
    key: key,
    options: options
  } do
    Req.Test.stub(__MODULE__, fn conn ->
      if conn.query_string != "" do
        conn = Plug.Conn.fetch_query_params(conn)
        assert conn.query_params["prefix"] == "test/area-captures/" <> key

        Plug.Conn.send_resp(
          conn,
          200,
          "<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>"
        )
      else
        Plug.Conn.send_resp(conn, 403, "<Error><Code>AccessDenied</Code></Error>")
      end
    end)

    assert {:error, :enoent} = MediaStorage.read(:area_captures, key, options)
  end

  test "bounds memory before accepting an oversized response", %{key: key, options: options} do
    Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 200, :binary.copy("x", 8_388_609)))
    assert {:error, :oversized} = MediaStorage.read(:visitor_snapshots, key, options)
  end

  test "paginates only within the configured namespace", %{key: key, options: options} do
    Req.Test.stub(__MODULE__, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      assert conn.query_params["prefix"] == "test/area-captures/"
      assert conn.query_params["max-keys"] == "1"

      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><IsTruncated>true</IsTruncated><NextContinuationToken>next&amp;token</NextContinuationToken><Contents><Key>test/area-captures/#{key}</Key><Size>4</Size><LastModified>2026-12-14T00:00:00Z</LastModified></Contents></ListBucketResult>"
      )
    end)

    assert {:ok, %{objects: [%{key: ^key, size: 4}], cursor: "next&token"}} =
             MediaStorage.list(:area_captures, Keyword.put(options, :page_size, 1))

    assert {:error, :invalid_listing_response} =
             MediaStorage.list(
               :area_captures,
               Keyword.merge(options, page_size: 1, cursor: "next&token")
             )
  end

  test "rejects malformed or hostile XML and absent configuration", %{options: options} do
    for body <- [
          "not xml",
          "<ListBucketResult/>",
          "<ListBucketResult><IsTruncated>true</IsTruncated></ListBucketResult>",
          "<!DOCTYPE x [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><ListBucketResult>&x;</ListBucketResult>"
        ] do
      Req.Test.stub(__MODULE__, &Plug.Conn.send_resp(&1, 200, body))
      assert {:error, :invalid_listing_response} = MediaStorage.list(:area_captures, options)
    end

    assert {:error, :invalid_storage_configuration} =
             MediaStorage.list(:area_captures, Keyword.delete(options, :bucket))

    assert {:error, :missing_credentials} =
             MediaStorage.list(:area_captures, Keyword.put(options, :credentials, []))
  end
end
