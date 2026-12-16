defmodule Sentinel.VisitorCounting.Persistence do
  @moduledoc "File ownership and DB deduplication for a supervised writer, outside media callbacks."
  alias Sentinel.{Repo, VisitorCounting}
  alias Sentinel.VisitorCounting.Snapshots
  alias Sentinel.MediaStorage.Cleanup

  def save(attrs, jpeg, options \\ []) do
    case VisitorCounting.event_by_key(attrs.dedupe_key) do
      nil ->
        save_with_key(
          attrs,
          jpeg,
          Snapshots.new_key(),
          Keyword.get(options, :transact, &Repo.transaction/1)
        )

      event ->
        {:ok, event, :existing}
    end
  rescue
    error in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, error.__struct__}
  end

  defp save_with_key(attrs, jpeg, key, transact) do
    # Upload before acquiring the deduplication lock; recheck the winning row
    # inside the transaction before attaching this writer's unique object.
    case Snapshots.write(key, jpeg) do
      :ok ->
        commit(attrs, key, transact)

      {:error, :unavailable} = error ->
        Cleanup.compensate(:visitor_snapshots, key)
        error

      error ->
        error
    end
  end

  defp commit(attrs, key, transact) do
    result =
      transact.(fn ->
        # Serialize identical keys across processes/nodes before creating an image.
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [attrs.dedupe_key])

        case VisitorCounting.event_by_key(attrs.dedupe_key) do
          nil ->
            with {:ok, event, status} <-
                   VisitorCounting.create_event(Map.put(attrs, :snapshot_key, key)) do
              {event, status}
            else
              {:error, reason} -> Repo.rollback(reason)
            end

          event ->
            {event, :existing}
        end
      end)

    case result do
      {:ok, {event, status}} ->
        if event.snapshot_key != key, do: Cleanup.discard_owned(:visitor_snapshots, key)
        {:ok, event, status}

      {:error, reason} ->
        Cleanup.compensate(:visitor_snapshots, key)
        {:error, reason}
    end
  rescue
    error in Postgrex.Error ->
      Cleanup.compensate(:visitor_snapshots, key)
      {:error, error.__struct__}

    error in DBConnection.ConnectionError ->
      # Connection loss during COMMIT is ambiguous. Keep the file for reconciliation
      # rather than risk deleting the image of an event that actually committed.
      {:error, error.__struct__}
  end
end
