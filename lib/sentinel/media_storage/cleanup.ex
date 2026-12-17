defmodule Sentinel.MediaStorage.Cleanup do
  @moduledoc "Durable, reference-checked deletions. Enqueue in the same transaction as row removal."
  import Ecto.Query
  alias Sentinel.{MediaStorage, Repo}
  alias Sentinel.MediaStorage.{Deletion, Local, Replica}

  @doc "Register a completed copy under shared reference locks, without holding a lock during PUT."
  def register_replica(namespace, key, options) do
    target = target(namespace, options)

    identity =
      :crypto.hash(:sha256, :erlang.term_to_binary({namespace, key, target}))
      |> Base.encode16(case: :lower)

    Repo.transact(fn ->
      if lock_references(namespace, key) do
        %Replica{}
        |> Replica.changeset(%{
          namespace: namespace,
          key: key,
          target: target,
          identity: identity
        })
        |> Repo.insert(on_conflict: :nothing, conflict_target: [:identity])
      else
        enqueue(namespace, key, options)
      end
    end)
    |> case do
      {:ok, _} -> :ok
      {:error, _} -> {:error, :replica_registration_failed}
    end
  end

  @doc "Call while the reference rows are locked, in the retention transaction."
  def enqueue_replicas(namespace, key) do
    Repo.all(from r in Replica, where: r.namespace == ^namespace and r.key == ^key)
    |> Enum.reduce_while({:ok, []}, fn replica, {:ok, acc} ->
      case enqueue(namespace, key, options(replica)) do
        {:ok, deletion} -> {:cont, {:ok, [{key, deletion.id} | acc]}}
        error -> {:halt, error}
      end
    end)
  end

  def forget_replicas(namespace, keys),
    do: Repo.delete_all(from r in Replica, where: r.namespace == ^namespace and r.key in ^keys)

  def enqueue(namespace, key, options \\ []) do
    kind = Keyword.get(options, :kind, :object)

    with :ok <- validate_deletion(namespace, key, kind) do
      enqueue_valid(namespace, key, kind, options)
    end
  end

  defp enqueue_valid(namespace, key, kind, options) do
    target = target(namespace, options)

    identity =
      :crypto.hash(:sha256, :erlang.term_to_binary({namespace, key, kind, target}))
      |> Base.encode16(case: :lower)

    at = Keyword.get(options, :next_attempt_at, DateTime.utc_now(:second))

    %Deletion{}
    |> Deletion.changeset(%{
      namespace: namespace,
      key: key,
      kind: kind,
      target: target,
      identity: identity,
      next_attempt_at: at
    })
    |> Repo.insert(
      on_conflict: {:replace, [:updated_at]},
      conflict_target: [:identity],
      returning: true
    )
  end

  # Historical rows may contain invalid names. Retention must still archive and
  # remove those rows; keep their failed deletion durable. The adapter validates
  # again before touching any filesystem path or issuing an object request.
  defp validate_deletion(namespace, key, :object)
       when namespace in [:area_captures, :visitor_snapshots, :hls] and
              is_binary(key) and byte_size(key) in 1..1024,
       do: :ok

  defp validate_deletion(:hls, prefix, :prefix)
       when is_binary(prefix) and byte_size(prefix) <= 1024 do
    if Regex.match?(~r/\A(?:[a-zA-Z0-9_-]+\/)+\z/, prefix),
      do: :ok,
      else: {:error, :unsafe_media_path}
  end

  defp validate_deletion(_, _, _), do: {:error, :unsafe_media_path}

  def compensate(namespace, key) do
    with {:ok, deletion} <- enqueue(namespace, key) do
      compensate_deletion(deletion.id)
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :cleanup_unavailable}
  end

  defp compensate_deletion(id) when id in [nil, false], do: :ok
  defp compensate_deletion(id), do: process(id)

  @doc "Only for a confirmed losing writer whose random key differs from the committed key."
  def discard_owned(namespace, key) do
    case MediaStorage.delete(namespace, key) do
      :ok -> :ok
      {:error, _} -> enqueue(namespace, key) |> discarded_owned()
    end
  end

  defp discarded_owned({:ok, _}), do: :ok
  defp discarded_owned(error), do: error

  def drain(options \\ []) do
    now = Keyword.get(options, :now, DateTime.utc_now(:second))
    limit = Keyword.get(options, :limit, 20)

    Repo.all(
      from d in Deletion,
        where: d.next_attempt_at <= ^now,
        order_by: [asc: d.next_attempt_at, asc: d.id],
        limit: ^limit,
        select: d.id
    )
    |> Enum.map(&{&1, process(&1, now)})
  end

  def renew(id) do
    at = DateTime.add(DateTime.utc_now(:second), 120)

    case Repo.update_all(from(d in Deletion, where: d.id == ^id and d.attempts == 0),
           set: [next_attempt_at: at]
         ) do
      {1, _} -> :ok
      _ -> {:error, :expired_session}
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :cleanup_unavailable}
  end

  def release(id) do
    Repo.update_all(from(d in Deletion, where: d.id == ^id),
      set: [next_attempt_at: DateTime.utc_now(:second)]
    )

    :ok
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :cleanup_unavailable}
  end

  def process(id, now \\ DateTime.utc_now(:second)) do
    case Repo.transact(fn ->
           deletion =
             Repo.one(
               from d in Deletion,
                 where: d.id == ^id and d.next_attempt_at <= ^now,
                 lock: "FOR UPDATE SKIP LOCKED"
             )

           process_deletion(deletion, now)
         end) do
      {:ok, result} -> result
      {:error, _} -> {:error, :cleanup_unavailable}
    end
  rescue
    _error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :cleanup_unavailable}
  end

  defp process_deletion(nil, _now), do: {:ok, :skipped}

  defp process_deletion(deletion, now) do
    result = perform(deletion)
    persist_deletion_result(result, deletion, now)
    {:ok, result}
  end

  defp persist_deletion_result(:ok, deletion, _now), do: Repo.delete!(deletion)

  defp persist_deletion_result({:error, reason}, deletion, now) do
    attempts = deletion.attempts + 1

    deletion
    |> Deletion.changeset(%{
      attempts: attempts,
      last_error: inspect(reason),
      next_attempt_at: DateTime.add(now, retry_delay(reason, attempts))
    })
    |> Repo.update!()
  end

  defp retry_delay(:more_objects, _attempts), do: 1
  defp retry_delay(_reason, attempts), do: min(3600, trunc(:math.pow(2, min(attempts, 10))))

  def referenced?(:visitor_snapshots, key),
    do:
      Repo.exists?(from e in Sentinel.VisitorCounting.PassageEvent, where: e.snapshot_key == ^key)

  def referenced?(:area_captures, key) do
    Repo.exists?(from e in Sentinel.AreaCaptures.Episode, where: e.snapshot_key == ^key) or
      Repo.exists?(from i in Sentinel.AreaCaptures.Image, where: i.snapshot_key == ^key)
  end

  def referenced?(:hls, _key), do: false

  defp lock_references(:visitor_snapshots, key) do
    Repo.all(
      from e in Sentinel.VisitorCounting.PassageEvent,
        where: e.snapshot_key == ^key,
        select: e.id,
        lock: "FOR SHARE"
    ) != []
  end

  defp lock_references(:area_captures, key) do
    episodes =
      Repo.all(
        from e in Sentinel.AreaCaptures.Episode,
          where: e.snapshot_key == ^key,
          select: e.id,
          lock: "FOR SHARE"
      )

    images =
      Repo.all(
        from i in Sentinel.AreaCaptures.Image,
          where: i.snapshot_key == ^key,
          select: i.id,
          lock: "FOR SHARE"
      )

    episodes != [] or images != []
  end

  defp perform(%{kind: :object} = deletion) do
    delete_unreferenced(referenced?(deletion.namespace, deletion.key), deletion)
  end

  defp perform(%{kind: :prefix, namespace: :hls, key: prefix} = deletion) do
    options = options(deletion)

    with {:ok, page} <-
           MediaStorage.list(:hls, Keyword.merge(options, prefix: prefix, page_size: 20)) do
      results = Enum.map(page.objects, &MediaStorage.delete(:hls, &1.key, options))

      cond do
        error = Enum.find(results, &match?({:error, _}, &1)) -> error
        page.objects != [] -> {:error, :more_objects}
        true -> :ok
      end
    end
  end

  defp delete_unreferenced(true, _deletion), do: :ok

  defp delete_unreferenced(false, deletion),
    do: MediaStorage.delete(deletion.namespace, deletion.key, options(deletion))

  defp target(namespace, options) do
    config = Keyword.merge(MediaStorage.config(), options)

    case Keyword.get(config, :backend, :local) do
      :local ->
        %{"backend" => "local", "root" => Local.root(namespace, options)}

      :s3 ->
        %{
          "backend" => "s3",
          "bucket" => Keyword.fetch!(config, :bucket),
          "region" => Keyword.fetch!(config, :region),
          "s3_prefix" => Keyword.fetch!(config, :s3_prefix)
        }
    end
  end

  defp options(%{namespace: namespace, target: %{"backend" => "local", "root" => root}}),
    do: [backend: :local, roots: %{namespace => root}]

  defp options(%{target: target}) do
    [
      backend: :s3,
      bucket: target["bucket"],
      region: target["region"],
      s3_prefix: target["s3_prefix"]
    ]
  end
end
