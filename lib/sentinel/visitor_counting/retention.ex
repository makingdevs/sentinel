defmodule Sentinel.VisitorCounting.Retention do
  @moduledoc "Finite retention in bounded batches. Delete rows first, then files; file errors remain reportable orphans."
  use GenServer
  require Logger
  import Ecto.Query
  alias Sentinel.{Repo, VisitorCounting}
  alias Sentinel.VisitorCounting.PassageEvent
  alias Sentinel.MediaStorage.Cleanup

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  @impl true
  def init(_opts) do
    Process.send_after(self(), :prune, 60_000)
    {:ok, nil}
  end

  @impl true
  def handle_info(:prune, state) do
    result =
      if Sentinel.MediaStorage.Pause.current(),
        do: %{file_errors: []},
        else: prune(dry_run: false)

    case result do
      %{file_errors: []} -> :ok
      _ -> Logger.warning("Visitor retention needs reconciliation; run mix visitors.retention")
    end

    Process.send_after(self(), :prune, 60_000)
    {:noreply, state}
  end

  def prune(opts \\ []) do
    days = Keyword.get(opts, :days, VisitorCounting.config(:retention_days, 7))

    cond do
      not is_integer(days) or days < 1 or days > 365 ->
        raise(ArgumentError, "retention must be 1..365 days")

      true ->
        nil
    end

    cutoff = DateTime.add(Keyword.get(opts, :now, DateTime.utc_now()), -days * 86_400)

    query =
      from e in PassageEvent,
        where: e.crossed_at < ^cutoff,
        order_by: [asc: e.crossed_at, asc: e.id],
        limit: 100

    cond do
      Keyword.get(opts, :dry_run, true) ->
        %{dry_run: true, candidates: Repo.all(query), deleted: 0, file_errors: []}

      true ->
        {:ok, {deleted, keys}} =
          Repo.transaction(fn ->
            events = Repo.all(from(e in query, lock: "FOR UPDATE SKIP LOCKED"))
            ids = Enum.map(events, & &1.id)
            Sentinel.OperationalReports.Archive.preserve!(ids)

            deletions =
              Enum.flat_map(events, fn event ->
                with {:ok, deletion} <- Cleanup.enqueue(:visitor_snapshots, event.snapshot_key),
                     {:ok, replicas} <-
                       Cleanup.enqueue_replicas(:visitor_snapshots, event.snapshot_key) do
                  [{event.snapshot_key, deletion.id} | replicas]
                else
                  {:error, reason} -> Repo.rollback(reason)
                end
              end)

            Repo.delete_all(from(e in PassageEvent, where: e.id in ^ids))
            Cleanup.forget_replicas(:visitor_snapshots, Enum.map(events, & &1.snapshot_key))
            {length(events), Enum.uniq(deletions)}
          end)

        case keys do
          [] -> nil
          _ -> Phoenix.PubSub.broadcast(Sentinel.PubSub, "visitor_events", :passages_pruned)
        end

        errors =
          Enum.flat_map(keys, fn {key, deletion_id} ->
            case Cleanup.process(deletion_id) do
              :ok -> []
              :skipped -> []
              {:error, reason} -> [{key, reason}]
            end
          end)

        %{dry_run: false, deleted: deleted, file_errors: errors}
    end
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, error.__struct__}
  end

  @doc "Read-only report; includes in-flight files, so never delete from this report without reconciliation."
  def orphans do
    orphan_page(nil, [])
  end

  defp orphan_page(cursor, acc) do
    case Sentinel.MediaStorage.list(:visitor_snapshots, cursor: cursor) do
      {:ok, page} ->
        keys = Enum.map(page.objects, & &1.key)

        referenced =
          Repo.all(from e in PassageEvent, where: e.snapshot_key in ^keys, select: e.snapshot_key)
          |> MapSet.new()

        orphans = Enum.reject(keys, &MapSet.member?(referenced, &1))

        case page.cursor do
          nil -> Enum.sort(acc ++ orphans)
          next -> orphan_page(next, acc ++ orphans)
        end

      {:error, reason} ->
        {:error, reason}
    end
  end
end
