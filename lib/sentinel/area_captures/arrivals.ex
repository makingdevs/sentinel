defmodule Sentinel.AreaCaptures.Arrivals do
  @moduledoc "Confirms occupancy changes using distinct, continuous observations."

  def new(count, captured_at),
    do: %{
      baseline: count,
      captured_at: captured_at,
      candidate: nil,
      since: nil,
      samples: 0,
      last_at: nil,
      observation: nil,
      context: nil
    }

  def observe(state, count, packet, opts \\ []) do
    context =
      {packet.source, packet.generation, packet.epoch, packet.revision, packet.width,
       packet.height}

    max_gap = Keyword.get(opts, :max_gap_ms, 500)

    state =
      if state.context != context or
           (state.last_at != nil and
              (packet.observed_at < state.last_at or packet.observed_at - state.last_at > max_gap)) do
        reset(state)
      else
        state
      end

    cond do
      state.observation == packet.observation and state.context == context ->
        {state, false}

      count <= 0 ->
        {reset(state), false}

      true ->
        state = %{
          state
          | context: context,
            last_at: packet.observed_at,
            observation: packet.observation
        }

        confirm(state, count, packet, opts)
    end
  end

  def reset(state),
    do: %{
      state
      | candidate: nil,
        since: nil,
        samples: 0,
        last_at: nil,
        observation: nil,
        context: nil
    }

  defp confirm(state, count, packet, opts) do
    state =
      if state.candidate == count do
        %{state | samples: state.samples + 1}
      else
        %{state | candidate: count, samples: 1, since: packet.observed_at}
      end

    confirmation_ms =
      if count < state.baseline,
        do: Keyword.get(opts, :decrease_confirmation_ms, 5_000),
        else: Keyword.get(opts, :confirmation_ms, 2_000)

    stable? =
      state.samples >= Keyword.get(opts, :confirmation_samples, 3) and
        packet.observed_at - state.since >= confirmation_ms

    ready? =
      DateTime.diff(packet.at, state.captured_at, :millisecond) >=
        Keyword.get(opts, :min_interval_ms, 10_000)

    cond do
      stable? and count > state.baseline and ready? ->
        {%{state | baseline: count, captured_at: packet.at}, true}

      stable? and count < state.baseline ->
        {%{state | baseline: count}, false}

      true ->
        {state, false}
    end
  end
end
