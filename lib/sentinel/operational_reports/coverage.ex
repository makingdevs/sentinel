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
    if Application.get_env(:sentinel, :operational_coverage_enabled, true) do
      case Process.whereis(__MODULE__) do
        nil ->
          :ok

        pid ->
          case Process.info(pid, :message_queue_len) do
            {:message_queue_len, n} when n < 256 ->
              GenServer.cast(pid, {:observe, camera, kind, revision, generation, at, monotonic})

            _ ->
              :dropped
          end
      end
    end
  end

  def invalidate(camera, kind, at) do
    if Application.get_env(:sentinel, :operational_coverage_enabled, true) and
         Process.whereis(__MODULE__) do
      GenServer.cast(__MODULE__, {:gap, camera, kind, at})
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

    pending =
      case previous do
        %{revision: ^revision, generation: ^generation, at: before, monotonic: stamp}
        when monotonic > stamp and monotonic - stamp <= max_gap ->
          if DateTime.diff(at, before, :millisecond) > 0 and
               DateTime.diff(at, before, :millisecond) <= max_gap do
            merge_pending(state.pending, {camera, kind, revision, before, at})
          else
            state.pending
          end

        _ ->
          state.pending
      end

    sample = %{revision: revision, generation: generation, at: at, monotonic: monotonic}
    samples = Map.put(state.samples, key, sample)
    # At most 256 source roles and 256 disjoint intervals retained per flush.
    samples = if map_size(samples) > 256, do: %{key => sample}, else: samples
    {:noreply, %{state | samples: samples, pending: Enum.take(pending, 256)}}
  end

  def handle_cast({:gap, camera, kind, at}, state) do
    # Losses must never evict older invalidations during a burst or DB outage.
    # One conservative bounding interval per configured camera/role keeps state
    # proportional to sources, rather than to the number of failed writes.
    gaps =
      Map.update(state.gaps, {camera, kind}, {at, at}, fn {first, last} ->
        {if(DateTime.compare(at, first) == :lt, do: at, else: first),
         if(DateTime.compare(at, last) == :gt, do: at, else: last)}
      end)

    {:noreply, %{state | gaps: gaps}}
  end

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
    if DateTime.compare(first, last) == :lt do
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
          "operations:#{camera}"
        ])

        field = if kind == "crossings", do: :rule_revision, else: :zone_revision
        enabled = if kind == "crossings", do: :crossings, else: :areas

        sources =
          Repo.all(
            from s in Source,
              where:
                s.camera_id == ^camera and s.from < ^last and
                  (is_nil(s.until) or s.until > ^first) and field(s, ^field) == ^revision and
                  field(s, ^enabled)
          )

        Enum.each(sources, fn s ->
          from = if DateTime.compare(first, s.from) == :lt, do: s.from, else: first
          until = if s.until && DateTime.compare(last, s.until) == :gt, do: s.until, else: last
          merge_interval(s.id, kind, from, until)
        end)

        {:ok, length(sources)}
      end)
    else
      {:error, :invalid_interval}
    end
  rescue
    _ in [Postgrex.Error, DBConnection.ConnectionError] -> {:error, :query_failed}
  end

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
          if DateTime.compare(g.from, at) == :lt, do: g.from, else: at
        end)

      last =
        Enum.reduce(gaps, last, fn g, at ->
          if DateTime.compare(g.until, at) == :gt, do: g.until, else: at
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
        if DateTime.compare(i.from, at) == :lt, do: i.from, else: at
      end)

    last =
      Enum.reduce(intervals, last, fn i, at ->
        if DateTime.compare(i.until, at) == :gt, do: i.until, else: at
      end)

    Repo.delete_all(query)

    %CoverageInterval{}
    |> CoverageInterval.changeset(%{source_id: source, kind: kind, from: first, until: last})
    |> Repo.insert!()
  end
end
