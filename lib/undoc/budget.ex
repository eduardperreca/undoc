defmodule Undoc.Budget do
  @moduledoc false
  # The bytes that a document may still expand to, from `:max_size`. A part counts
  # each time it is read, since a file can name one a thousand times, and what is
  # made from the parts counts apart. Files inside a file share its budget.

  @kinds %{read: 1, made: 2}

  def new(max_size) do
    budget = :counters.new(2, [])
    for {_, i} <- @kinds, do: :counters.put(budget, i, max_size)
    budget
  end

  def left(budget), do: :counters.get(budget, @kinds.read)

  def spend(budget, kind, bytes) do
    :counters.sub(budget, @kinds[kind], bytes)
    if :counters.get(budget, @kinds[kind]) < 0, do: raise(Undoc.Error, reason: :too_large)
  end
end
