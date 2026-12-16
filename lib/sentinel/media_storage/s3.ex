defmodule Sentinel.MediaStorage.S3 do
  @moduledoc "Signed, bounded S3 requests using Req. Credentials are resolved for every request."
  @behaviour Sentinel.MediaStorage
  import SweetXml, only: [sigil_x: 2, xpath: 2]
  alias Sentinel.MediaStorage

  @namespaces %{
    area_captures: "area-captures",
    visitor_snapshots: "visitor-snapshots",
    hls: "hls"
  }

  @impl true
  def write(namespace, key, body, options) do
    headers = [
      {"content-type", content_type(namespace, key)},
      {"x-amz-checksum-sha256", Base.encode64(:crypto.hash(:sha256, body))}
    ]

    headers = if namespace == :hls, do: headers, else: [{"if-none-match", "*"} | headers]

    case request(:put, namespace, key, [body: body, headers: headers], options) do
      {:ok, %{status: status}} when status in [200, 201] ->
        :ok

      {:ok, %{status: 412}} ->
        case read(namespace, key, options) do
          {:ok, ^body} -> :ok
          {:ok, _} -> {:error, :integrity_mismatch}
          error -> error
        end

      result ->
        failure(result)
    end
  end

  @impl true
  def read(namespace, key, options) do
    case request(:get, namespace, key, [], options) do
      {:ok, %{status: 200, body: body}} ->
        {:ok, body}

      {:ok, %{status: 404, body: body}} ->
        if String.contains?(body, "<Code>NoSuchKey</Code>"),
          do: {:error, :enoent},
          else: {:error, :unavailable}

      {:ok, %{status: 403}} ->
        # A prefix-restricted ListBucket grant can make GET return 403 for an
        # absent key. Confirm absence with a narrowly scoped list, never by
        # treating a generic permission error as a missing image.
        case list(namespace, Keyword.merge(options, prefix: key, page_size: 1)) do
          {:ok, %{objects: []}} -> {:error, :enoent}
          {:ok, _} -> {:error, :access_denied}
          {:error, :access_denied} -> {:error, :access_denied}
          {:error, _} -> {:error, :unavailable}
        end

      result ->
        failure(result)
    end
  end

  @impl true
  def delete(namespace, key, options) do
    case request(:delete, namespace, key, [], options) do
      {:ok, %{status: status}} when status in [200, 204] -> :ok
      result -> failure(result)
    end
  end

  @impl true
  def list(namespace, options) do
    with {:ok, config} <- configuration(options) do
      base = object_prefix(namespace, config)

      params = [
        {"list-type", "2"},
        {"encoding-type", "url"},
        {"prefix", base <> Keyword.get(options, :prefix, "")},
        {"max-keys", Keyword.get(options, :page_size, 100)}
      ]

      params =
        case Keyword.get(options, :cursor) do
          nil ->
            params

          cursor when is_binary(cursor) and byte_size(cursor) <= 4096 ->
            [{"continuation-token", cursor} | params]
        end

      case request(:get, namespace, nil, [params: params], options) do
        {:ok, %{status: 200, body: body}} ->
          parse_page(body, namespace, base, Keyword.get(options, :cursor))

        result ->
          failure(result)
      end
    end
  end

  def configuration(options \\ []) do
    config = Keyword.merge(MediaStorage.config(), options)
    region = Keyword.get(config, :region)
    bucket = Keyword.get(config, :bucket)
    prefix = Keyword.get(config, :s3_prefix)

    if is_binary(region) and Regex.match?(~r/\A[a-z]{2}-[a-z0-9-]+-\d\z/, region) and
         is_binary(bucket) and Regex.match?(~r/\A[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z/, bucket) and
         is_binary(prefix) and Regex.match?(~r/\A[a-zA-Z0-9_-]+(?:\/[a-zA-Z0-9_-]+)*\z/, prefix) do
      {:ok, config}
    else
      {:error, :invalid_storage_configuration}
    end
  end

  defp credentials(config) do
    credentials =
      case Keyword.get(config, :credentials) do
        nil ->
          [
            access_key_id: System.get_env("AWS_ACCESS_KEY_ID"),
            secret_access_key: System.get_env("AWS_SECRET_ACCESS_KEY"),
            token: System.get_env("AWS_SESSION_TOKEN")
          ]

        provider when is_function(provider, 0) ->
          provider.()

        credentials when is_list(credentials) ->
          credentials
      end

    if Enum.all?(
         [:access_key_id, :secret_access_key],
         &(is_binary(credentials[&1]) and credentials[&1] != "")
       ) do
      {:ok, Keyword.merge(credentials, region: Keyword.fetch!(config, :region), service: :s3)}
    else
      {:error, :missing_credentials}
    end
  end

  defp request(method, namespace, key, request_options, options) do
    start = System.monotonic_time()

    result =
      with {:ok, config} <- configuration(options), {:ok, credentials} <- credentials(config) do
        object = if key, do: "/" <> object_prefix(namespace, config) <> key, else: ""

        url =
          "https://s3.#{Keyword.fetch!(config, :region)}.amazonaws.com/#{Keyword.fetch!(config, :bucket)}#{object}"

        limit = if key, do: MediaStorage.limit(namespace), else: 2_097_152

        request_options =
          [
            method: method,
            url: url,
            aws_sigv4: credentials,
            redirect: false,
            raw: true,
            retry: :transient,
            max_retries: 1,
            retry_delay: fn _ -> 200 end,
            retry_log_level: false,
            receive_timeout: 5_000,
            pool_timeout: 1_000,
            connect_options: [timeout: 3_000],
            into: bounded_body(limit)
          ]
          |> Keyword.merge(request_options)
          |> Keyword.merge(Keyword.get(config, :req_options, []))

        case Req.request(request_options) do
          {:ok, %{private: %{sentinel_oversized: true}}} ->
            {:error, :oversized}

          {:ok, response} ->
            {:ok,
             %{
               response
               | body: response.body |> List.wrap() |> Enum.reverse() |> IO.iodata_to_binary()
             }}

          {:error, _error} ->
            {:error, :unavailable}
        end
      end

    status =
      case result do
        {:ok, response} -> response.status
        {:error, reason} -> reason
      end

    :telemetry.execute(
      [:sentinel, :media_storage, :request],
      %{duration: System.monotonic_time() - start},
      %{backend: :s3, operation: method, namespace: namespace, status: status}
    )

    result
  end

  defp bounded_body(limit) do
    fn {:data, data}, {request, response} ->
      size = Map.get(response.private, :sentinel_bytes, 0) + byte_size(data)

      if size > limit do
        {:halt,
         {request,
          %{response | body: "", private: Map.put(response.private, :sentinel_oversized, true)}}}
      else
        response = %{
          response
          | body: [data | List.wrap(response.body)],
            private: Map.put(response.private, :sentinel_bytes, size)
        }

        {:cont, {request, response}}
      end
    end
  end

  defp parse_page(body, namespace, prefix, previous) do
    doc = SweetXml.parse(body, dtd: :none, quiet: true)
    entries = xpath(doc, ~x"/ListBucketResult/Contents"el)
    token = xpath(doc, ~x"/ListBucketResult/NextContinuationToken/text()"s)
    truncated = xpath(doc, ~x"/ListBucketResult/IsTruncated/text()"s)
    truncated? = truncated == "true"

    objects =
      Enum.map(entries, fn entry ->
        key = entry |> xpath(~x"./Key/text()"s) |> URI.decode()

        %{
          key: String.replace_prefix(key, prefix, ""),
          size: xpath(entry, ~x"./Size/text()"i),
          modified_at: xpath(entry, ~x"./LastModified/text()"s),
          scoped?: String.starts_with?(key, prefix)
        }
      end)

    if xpath(doc, ~x"/ListBucketResult"e) != nil and truncated in ["true", "false"] and
         Enum.all?(
           objects,
           &(&1.scoped? and &1.size >= 0 and MediaStorage.validate_key(namespace, &1.key) == :ok)
         ) and
         (not truncated? or (token != "" and token != previous)) do
      {:ok,
       %{objects: Enum.map(objects, &Map.delete(&1, :scoped?)), cursor: if(truncated?, do: token)}}
    else
      {:error, :invalid_listing_response}
    end
  rescue
    _error in [RuntimeError, ArgumentError] -> {:error, :invalid_listing_response}
  catch
    :exit, _ -> {:error, :invalid_listing_response}
  end

  defp failure({:error, _} = error), do: error
  defp failure({:ok, %{status: status}}) when status in [401, 403], do: {:error, :access_denied}
  defp failure({:ok, %{status: status}}) when status in [409, 412], do: {:error, :conflict}
  defp failure({:ok, _response}), do: {:error, :unavailable}

  defp object_prefix(namespace, config),
    do: Keyword.fetch!(config, :s3_prefix) <> "/" <> Map.fetch!(@namespaces, namespace) <> "/"

  defp content_type(:hls, key) do
    case Path.extname(key) do
      ".m3u8" -> "application/vnd.apple.mpegurl"
      ".m4s" -> "video/iso.segment"
      ".mp4" -> "video/mp4"
    end
  end

  defp content_type(_, _), do: "image/jpeg"
end
