defmodule Undoc.Ole do
  @moduledoc false
  # The container of Outlook messages and of Office files before 2007: a small
  # file system, with a table that says which sector follows each one.

  @free 0xFFFFFFFA

  # %{"storage/stream" => {first sector, size}} and what it takes to read them.
  def open(
        <<0xD0CF11E0A1B11AE1::64, _::binary-22, shift::little-16, mini::little-16, _::binary-14,
          directory::little-32, _::binary-4, cutoff::little-32, mini_fat::little-32, _::binary-4,
          difat::little-32, _::binary-4, first::binary-436, _::binary>> = binary
      )
      when shift in [9, 12] and mini == 6 do
    ole = %{binary: binary, size: 2 ** shift, cutoff: cutoff, fat: "", mini_fat: "", mini: ""}

    # Each sector of the table counts once, or a loop could make it endless.
    fat =
      for(<<sector::little-32 <- first <> difat(ole, difat, 0)>>, sector < @free, do: sector)
      |> Enum.uniq()
      |> Enum.map(&sector(ole, &1))

    ole = %{ole | fat: IO.iodata_to_binary(fat)}
    entries = ole |> chain(directory) |> entries()
    {_, start, size, _, _, _} = Map.get(entries, 0) || malformed()

    Map.merge(ole, %{
      mini_fat: chain(ole, mini_fat),
      mini: ole |> chain(start) |> cut(size),
      streams: entries |> streams() |> Map.new()
    })
  end

  def open(_binary), do: malformed()

  def names(ole), do: Map.keys(ole.streams)

  # The bytes of a stream, or nil.
  def read(ole, name) do
    case ole.streams do
      %{^name => {start, size}} when size < ole.cutoff ->
        ole.mini_fat
        |> follow(start, div(byte_size(ole.mini), 64) + 1)
        |> Enum.map(&part(ole.mini, &1 * 64, 64))
        |> IO.iodata_to_binary()
        |> cut(size)

      %{^name => {start, size}} ->
        ole |> chain(start) |> cut(size)

      _ ->
        nil
    end
  end

  # Tenths of microseconds since 1601, or nil.
  def time(ticks) when ticks > 0,
    do: NaiveDateTime.add(~N[1601-01-01 00:00:00], div(ticks, 10_000_000))

  def time(_ticks), do: nil

  defp malformed, do: raise(Undoc.Error, reason: {:malformed, :ole})

  defp sector(ole, n), do: part(ole.binary, (n + 1) * ole.size, ole.size)

  defp part(binary, from, _size) when from >= byte_size(binary), do: ""

  defp part(binary, from, size),
    do: binary_part(binary, from, min(size, byte_size(binary) - from))

  defp cut(binary, size), do: binary_part(binary, 0, min(size, byte_size(binary)))

  # Large files keep the rest of the list of the table's sectors in a chain, where
  # the last number of a sector is the next one.
  defp difat(ole, n, count) do
    if n >= @free or count > div(byte_size(ole.binary), ole.size) do
      ""
    else
      size = ole.size - 4

      case sector(ole, n) do
        <<sectors::binary-size(^size), next::little-32>> ->
          sectors <> difat(ole, next, count + 1)

        _ ->
          ""
      end
    end
  end

  defp chain(ole, start) do
    ole.fat
    |> follow(start, div(byte_size(ole.binary), ole.size) + 1)
    |> Enum.map(&sector(ole, &1))
    |> IO.iodata_to_binary()
  end

  # The sectors from `n` on. More than the file has means that they loop.
  defp follow(_table, n, _left) when n >= @free, do: []
  defp follow(_table, _n, 0), do: malformed()

  defp follow(table, n, left) do
    case part(table, n * 4, 4) do
      <<next::little-32>> -> [n | follow(table, next, left - 1)]
      _ -> [n]
    end
  end

  # %{number => {name, start, size, left, right, child}}
  defp entries(directory) do
    for {<<name::binary-64, length::little-16, type, _, left::little-32, right::little-32,
           child::little-32, _::binary-36, start::little-32, size::little-32, _::32>>, i} <-
          Enum.with_index(for <<entry::binary-128 <- directory>>, do: entry),
        type in [1, 2, 5],
        into: %{} do
      name = name |> cut(max(length - 2, 0)) |> Undoc.Charset.decode("utf16le")
      {i, {name, start, if(type == 1, do: nil, else: size), left, right, child}}
    end
  end

  # Siblings form a tree of their own. `seen` makes each entry count once.
  defp streams(entries) do
    {_, _, _, _, _, child} = entries[0]
    {streams, _seen} = walk(child, "", entries, {[], %{0 => true}})
    streams
  end

  defp walk(i, path, entries, {acc, seen}) do
    case entries do
      %{^i => {name, start, size, left, right, child}} when not is_map_key(seen, i) ->
        state = {acc, Map.put(seen, i, true)}
        state = walk(left, path, entries, state)
        state = walk(right, path, entries, state)

        if size do
          {acc, seen} = state
          {[{path <> name, {start, size}} | acc], seen}
        else
          walk(child, path <> name <> "/", entries, state)
        end

      _ ->
        {acc, seen}
    end
  end
end
