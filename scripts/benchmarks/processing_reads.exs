# Run without starting cameras or the application:
# MIX_ENV=prod elixir scripts/benchmarks/processing_reads.exs
# Compares ETS operations, not end-to-end stream performance.
if System.get_env("MIX_ENV") != "prod", do: raise("Run with MIX_ENV=prod")

measure = fn label, baseline, projected ->
  baseline.()
  projected.()

  times = fn operation ->
    for _ <- 1..3 do
      {microseconds, _} =
        :timer.tc(fn -> Enum.reduce(1..10_000, nil, fn _, _ -> operation.() end) end)

      microseconds
    end
    |> Enum.sort()
    |> Enum.at(1)
  end

  IO.inspect(%{baseline_us: times.(baseline), projected_us: times.(projected)}, label: label)
end

cache = :ets.new(:cache_benchmark, [:set])
generation = make_ref()
frame = %{jpeg: :binary.copy(<<0>>, 100_000), width: 1920, height: 1080, received_mono: 0}

:ets.insert(
  cache,
  {:cache, %{generation: generation, frames: List.duplicate(frame, 6), bytes: 600_000}}
)

read_cache = fn ->
  [{:cache, value}] = :ets.lookup(cache, :cache)
  value.generation
end

read_generation = fn ->
  [[value]] = :ets.match(cache, {:cache, %{generation: :"$1"}})
  value
end

true = read_cache.() == read_generation.()
measure.("generation, 6 frames, median of 3 x 10000 reads", read_cache, read_generation)
:ets.delete(cache)

for capacity <- [8, 128] do
  queue = :ets.new(:queue_benchmark, [:set])

  for slot <- 1..capacity,
      do: :ets.insert(queue, {{:job, slot}, slot, %{payload: frame.jpeg, areas: [frame]}})

  list_jobs = fn -> :ets.match_object(queue, {{:job, :_}, :_, :_}) |> length() end
  count_jobs = fn -> :ets.select_count(queue, [{{{:job, :_}, :_, :_}, [], [true]}]) end
  true = list_jobs.() == count_jobs.()
  measure.("queued, #{capacity} jobs, median of 3 x 10000 reads", list_jobs, count_jobs)
  :ets.delete(queue)
end
