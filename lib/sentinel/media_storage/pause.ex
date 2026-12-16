defmodule Sentinel.MediaStorage.Pause do
  @moduledoc "Local operator handshake for draining captures before a backend switch. No database settings change."

  def root,
    do:
      Application.get_env(:sentinel, :media_pause_root, Path.expand("tmp/media-storage-control"))

  def current do
    case read("request.json") do
      %{"nonce" => nonce} when is_binary(nonce) ->
        if Regex.match?(~r/\A[0-9a-f]{32}\z/, nonce), do: nonce

      _ ->
        nil
    end
  end

  def request do
    with :ok <- File.mkdir_p(root()), :ok <- File.chmod(root(), 0o700) do
      nonce = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

      case File.open(Path.join(root(), "request.json"), [:write, :exclusive, :binary]) do
        {:ok, file} ->
          try do
            :ok = File.chmod(Path.join(root(), "request.json"), 0o600)

            :ok =
              IO.binwrite(
                file,
                Jason.encode!(%{
                  nonce: nonce,
                  requested_at: DateTime.to_iso8601(DateTime.utc_now())
                })
              )

            :ok = :file.sync(file)
            {:ok, nonce}
          after
            File.close(file)
          end

        {:error, :eexist} ->
          {:error, :already_paused}

        error ->
          error
      end
    end
  end

  def release(nonce) do
    if current() == nonce and is_binary(nonce),
      do: File.rm(Path.join(root(), "request.json")),
      else: {:error, :pause_token_mismatch}
  end

  def begin(namespace, nonce, stats) do
    previous = read("#{namespace}.json")

    if not (is_map(previous) and previous["nonce"] == nonce),
      do: write(namespace, nonce, "pausing", stats, stats)

    :ok
  end

  def acknowledge(namespace, nonce, stats) do
    previous = read("#{namespace}.json")

    baseline =
      if is_map(previous) and previous["nonce"] == nonce, do: previous["baseline"], else: stats

    write(namespace, nonce, "paused", baseline, stats)
  end

  def status do
    nonce = current()

    acks =
      Map.new([:area_captures, :visitor_snapshots], fn namespace ->
        {namespace, read("#{namespace}.json")}
      end)

    drained? =
      is_binary(nonce) and
        Enum.all?(acks, fn {_namespace, ack} ->
          is_map(ack) and is_map(ack["stats"]) and is_map(ack["baseline"]) and
            ack["nonce"] == nonce and ack["phase"] == "paused" and ack["stats"]["queued"] == 0 and
            Enum.all?(~w(dropped failures discarded), fn metric ->
              Map.get(ack["stats"], metric, 0) <= Map.get(ack["baseline"], metric, 0)
            end)
        end)

    %{nonce: nonce, drained?: drained?, acknowledgements: acks}
  end

  defp write(namespace, nonce, phase, baseline, stats) do
    if current() == nonce do
      path = Path.join(root(), "#{namespace}.json")
      temporary = path <> ".pending"

      with :ok <-
             File.write(
               temporary,
               Jason.encode!(%{
                 nonce: nonce,
                 phase: phase,
                 baseline: baseline,
                 stats: stats,
                 at: DateTime.to_iso8601(DateTime.utc_now())
               }),
               [:binary, :sync]
             ),
           :ok <- File.chmod(temporary, 0o600),
           do: File.rename(temporary, path)
    else
      :ok
    end
  end

  defp read(name) do
    path = Path.join(root(), name)

    with {:ok, %{type: :regular, size: size}} <- File.lstat(path),
         true <- size <= 4096,
         {:ok, body} <- File.read(path),
         {:ok, value} <- Jason.decode(body) do
      value
    else
      _ -> nil
    end
  end
end
