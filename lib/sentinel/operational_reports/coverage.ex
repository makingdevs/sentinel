defmodule Sentinel.OperationalReports.Coverage do
  @moduledoc """
  Conservative valid observation intervals. Only consecutive fresh samples of
  the same generation/revision within max_box_age_ms support an interval.
  Pending intervals flush every five seconds; crashes lose evidence, never
  fabricate coverage. Database failures and queue saturation leave unknown gaps.
  """
  use GenServer
  import Ecto.Query
  require Logger
  alias Sentinel.Repo
  alias Sentinel.OperationalReports.{Source, CoverageInterval, ObservationGap}

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def observe(camera, kind, revision, generation, at, monotonic) do
    sample = {:observe, camera, kind, revision, generation, at, monotonic}
    observe_enabled(Application.get_env(:sentinel, :operational_coverage_enabled, true), sample)
  end

  defp observe_enabled(enabled, _sample) when enabled in [nil, false], do: nil
  defp observe_enabled(_enabled, sample), do: observe_process(Process.whereis(__MODULE__), sample)

  defp observe_process(nil, _sample), do: :ok

  defp observe_process(pid, sample),
    do: admit_observation(Process.info(pid, :message_queue_len), pid, sample)

  defp admit_observation({:message_queue_len, n}, pid, sample) when n < 256,
    do: GenServer.cast(pid, sample)

  defp admit_observation(_queue, _pid, _sample), do: :dropped

  def invalidate(camera, kind, at) do
    case Application.get_env(:sentinel, :operational_coverage_enabled, true) and
           Process.whereis(__MODULE__) do
      pid when is_pid(pid) -> GenServer.cast(__MODULE__, {:gap, camera, kind, at})
      _ -> nil
    end

    :ok
  end

  @impl true
  def init(opts) do
    Process.send_after(self(), :flush, 5_000)

    {:ok,
     %{
       samples: %{},
       pending: [],
       gaps: %{},
       persist: Keyword.get(opts, :persist, &record_interval/5)
     }}
  end

  @impl true
  def handle_cast({:observe, camera, kind, revision, generation, at, monotonic}, state) do
    key = {camera, kind}
    previous = Map.get(state.samples, key)
    max_gap = Sentinel.Detection.get(:max_box_age_ms, 500)

    sample = %{revision: revision, generation: generation, at: at, monotonic: monotonic}
    pending = extend_pending(previous, sample, max_gap, state.pending, key)
    samples = state.samples |> Map.put(key, sample) |> bound_samples(key, sample)
    {:noreply, %{state | samples: samples, pending: Enum.take(pending, 256)}}
  end

  def handle_cast({:gap, camera, kind, at}, state) do
    # Losses must never evict older invalidations during a burst or DB outage.
    # One conservative bounding interval per configured camera/role keeps state
    # proportional to sources, rather than to the number of failed writes.
    gaps =
      Map.update(state.gaps, {camera, kind}, {at, at}, fn {first, last} ->
        {earlier(at, first), later(at, last)}
      end)

    {:noreply, %{state | gaps: gaps}}
  end

  defp extend_pending(
         %{revision: revision, generation: generation, at: before, monotonic: stamp},
         %{revision: revision, generation: generation, at: at, monotonic: monotonic},
         max_gap,
         pending,
         {camera, kind}
       )
       when monotonic > stamp and monotonic - stamp <= max_gap do
    elapsed = DateTime.diff(at, before, :millisecond)
    extend_wall_interval(elapsed, max_gap, pending, {camera, kind, revision, before, at})
  end

  defp extend_pending(_previous, _sample, _max_gap, pending, _key), do: pending

  defp extend_wall_interval(elapsed, max_gap, pending, interval)
       when elapsed > 0 and elapsed <= max_gap,
       do: merge_pending(pending, interval)

  defp extend_wall_interval(_elapsed, _max_gap, pending, _interval), do: pending

  # At most 256 source roles and 256 disjoint intervals retained per flush.
  defp bound_samples(samples, key, sample) when map_size(samples) > 256, do: %{key => sample}
  defp bound_samples(samples, _key, _sample), do: samples

  defp merge_pending(pending, {camera, kind, revision, first, last} = interval) do
    case Enum.find_index(pending, fn {c, k, r, _, ending} ->
           {c, k, r} == {camera, kind, revision} and ending == first
         end) do
      nil ->
        [interval | pending]

      index ->
        List.update_at(pending, index, fn {c, k, r, beginning, _} ->
          {c, k, r, beginning, last}
        end)
    end
  end

  @impl true
  def handle_info(:flush, state) do
    Enum.each(state.pending, fn {camera, kind, revision, first, last} ->
      case state.persist.(camera, kind, revision, first, last) do
        {:ok, _} ->
          :ok

        {:error, _} ->
          Logger.warning("Operational coverage interval not persisted", camera_id: camera)
      end
    end)

    failed_gaps =
      Enum.filter(state.gaps, fn {{camera, kind}, {first, last}} ->
        radius = Sentinel.Detection.get(:max_box_age_ms, 500)

        match?(
          {:error, _},
          record_gap(
            camera,
            kind,
            DateTime.add(first, -radius, :millisecond),
            DateTime.add(last, radius, :millisecond)
          )
        )
      end)
      |> Map.new()

    Process.send_after(self(), :flush, 5_000)
    {:noreply, %{state | pending: [], gaps: failed_gaps}}
  end

  @doc "Internal evidence API. Split at effective source revisions; union overlaps under a per-camera lock."
  def record_interval(camera, kind, revision, first, last) when kind in ~w(crossings areas) do
    record_valid_interval(DateTime.compare(first, last), camera, kind, revision, first, last)
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :query_failed}
  end

  defp record_valid_interval(:lt, camera, kind, revision, first, last) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "operations:#{camera}"
      ])

      {revision_field, enabled_field} = source_fields(kind)

      sources =
        Repo.all(
          from s in Source,
            where:
              s.camera_id == ^camera and s.from < ^last and
                (is_nil(s.until) or s.until > ^first) and field(s, ^revision_field) == ^revision and
                field(s, ^enabled_field)
        )

      Enum.each(sources, fn source ->
        from = clip_start(first, source.from)
        until = source_ending(last, source.until)
        merge_interval(source.id, kind, from, until)
      end)

      {:ok, length(sources)}
    end)
  end

  defp record_valid_interval(_order, _camera, _kind, _revision, _first, _last),
    do: {:error, :invalid_interval}

  defp source_fields("crossings"), do: {:rule_revision, :crossings}
  defp source_fields(_kind), do: {:zone_revision, :areas}

  defp clip_start(first, from), do: select_time(DateTime.compare(first, from), :lt, from, first)

  defp source_ending(last, ending) when ending in [nil, false], do: last

  defp source_ending(last, ending),
    do: select_time(DateTime.compare(last, ending), :gt, ending, last)

  defp earlier(a, b), do: select_time(DateTime.compare(a, b), :lt, a, b)
  defp later(a, b), do: select_time(DateTime.compare(a, b), :gt, a, b)
  defp select_time(order, order, a, _b), do: a
  defp select_time(_order, _wanted, _a, b), do: b

  def record_gap(camera, kind, first, last) when kind in ~w(crossings areas) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
        "operations:#{camera}"
      ])

      query =
        from g in ObservationGap,
          where:
            g.camera_id == ^camera and g.kind == ^kind and g.from <= ^last and g.until >= ^first

      gaps = Repo.all(query)

      first =
        Enum.reduce(gaps, first, fn g, at ->
          earlier(g.from, at)
        end)

      last =
        Enum.reduce(gaps, last, fn g, at ->
          later(g.until, at)
        end)

      Repo.delete_all(query)

      result =
        %ObservationGap{}
        |> ObservationGap.changeset(%{camera_id: camera, kind: kind, from: first, until: last})
        |> Repo.insert()

      result
    end)
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :query_failed}
  end

  defp merge_interval(source, kind, first, last) do
    query =
      from c in CoverageInterval,
        where:
          c.source_id == ^source and c.kind == ^kind and c.from <= ^last and c.until >= ^first

    intervals = Repo.all(query)

    first =
      Enum.reduce(intervals, first, fn i, at ->
        earlier(i.from, at)
      end)

    last =
      Enum.reduce(intervals, last, fn i, at ->
        later(i.until, at)
      end)

    Repo.delete_all(query)

    %CoverageInterval{}
    |> CoverageInterval.changeset(%{source_id: source, kind: kind, from: first, until: last})
    |> Repo.insert!()
  end
end
