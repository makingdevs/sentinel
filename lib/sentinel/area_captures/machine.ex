defmodule Sentinel.AreaCaptures.Machine do
  @moduledoc "Pure occupancy transitions. Unknown observations and discontinuities restart absence confirmation."
  def new(open? \\ false),
    do: %{open?: open?, absent_since: nil, last_at: nil, context: nil, observation: nil}

  def observe(machine, status, at, context, observation, opts \\ []) do
    grace = Keyword.get(opts, :absence_grace_ms, 10_000)
    max_gap = Keyword.get(opts, :max_gap_ms, 500)

    machine =
      if machine.context != context or
           (machine.last_at != nil and (at - machine.last_at > max_gap or at < machine.last_at)) do
        %{machine | absent_since: nil, last_at: nil, observation: nil, context: context}
      else
        machine
      end

    cond do
      status == :unavailable ->
        {%{machine | absent_since: nil, last_at: nil, observation: nil}, :none}

      machine.observation == observation ->
        {machine, :none}

      status == :occupied ->
        action = if machine.open?, do: :seen, else: :open

        {%{machine | open?: true, absent_since: nil, last_at: at, observation: observation},
         action}

      status == :empty ->
        empty(machine, at, observation, grace)
    end
  end

  defp empty(%{open?: false} = machine, at, observation, _grace),
    do: {%{machine | last_at: at, observation: observation}, :none}

  defp empty(machine, at, observation, grace) do
    since = machine.absent_since || at
    close? = at - since >= grace

    {%{
       machine
       | open?: not close?,
         absent_since: if(close?, do: nil, else: since),
         last_at: at,
         observation: observation
     }, if(close?, do: :close, else: :none)}
  end
end
