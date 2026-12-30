defmodule Undoc.Chunks do
  @moduledoc false
  # Splits Markdown for `Undoc.chunks/2`: into blocks, then into units (a block with
  # the headings right above it), and packs units until a chunk is full.

  @default_max 2000

  def split(input, opts) do
    opts = Keyword.validate!(opts, max: @default_max, size: &String.length/1)
    max = opts[:max]

    if not (is_integer(max) and max > 0),
      do: raise(ArgumentError, "expected :max to be a positive integer, got: #{inspect(max)}")

    limit = %{max: max, size: opts[:size]}

    input
    |> List.wrap()
    |> Enum.with_index(1)
    |> Enum.map(fn {text, page} ->
      for block <- blocks(text), do: Map.put(block, :pages, page..page)
    end)
    |> join_pages()
    |> units([], [], [])
    |> Enum.flat_map(&fit(&1, limit))
    |> pack(limit)
    |> Enum.map(&chunk(&1, is_list(input)))
  end

  # The tables, for `Undoc.tables/1`.
  def tables(input) do
    blocks =
      for {text, page} <- input |> List.wrap() |> Enum.with_index(1),
          block <- blocks(text),
          do: Map.put(block, :pages, page..page)

    for %{block: %{kind: :table} = table} = unit <- units(blocks, [], [], []) do
      %{
        rows: for("|" <> _ = line <- [hd(table.header) | table.lines], do: cells(line)),
        headings: unit.path,
        page: if(is_list(input), do: table.pages.first)
      }
    end
  end

  defp cells(line) do
    line
    |> String.trim()
    |> String.trim_leading("|")
    |> String.replace(~r/(?<!\\)\|\z/, "")
    |> String.split(~r/(?<!\\)\|/)
    |> Enum.map(&plain/1)
  end

  # Without the marks around a whole cell, and the backslashes of the converters.
  defp plain(cell) do
    cell
    |> String.trim()
    |> String.replace(~r/\A(\*{1,3})([^*]+)\1\z/, "\\2")
    |> String.replace(~r/\\([|*_])/, "\\1")
  end

  # Blocks are what blank lines separate. A heading is one also without them, and
  # blank lines inside fenced code don't count.
  defp blocks(text) do
    {blocks, open, _fence} =
      text
      |> String.split("\n")
      |> Enum.reduce({[], [], nil}, fn line, {blocks, open, fence} ->
        cond do
          fence != nil and closes?(line, fence) -> {[code([line | open]) | blocks], [], nil}
          fence != nil -> {blocks, [line | open], fence}
          mark = fence(line) -> {close(blocks, open), [line], mark}
          String.trim(line) == "" -> {close(blocks, open), [], nil}
          heading = heading(line) -> {[heading | close(blocks, open)], [], nil}
          true -> {blocks, [line | open], nil}
        end
      end)

    blocks |> close(open) |> Enum.reverse()
  end

  defp fence(line) do
    case Regex.run(~r/\A {0,3}(`{3,}|~{3,})/, line) do
      [_, mark] -> mark
      nil -> nil
    end
  end

  defp closes?(line, fence) do
    line = String.trim(line)
    String.starts_with?(line, fence) and String.trim(line, String.first(fence)) == ""
  end

  defp heading(line) do
    case Regex.run(~r/\A(\#{1,6}) +(.*\S)/, line) do
      [text, marks, title] -> %{kind: :heading, level: byte_size(marks), title: title, text: text}
      nil -> nil
    end
  end

  defp close(blocks, []), do: blocks

  defp close(blocks, lines) do
    case Enum.reverse(lines) do
      ["|" <> _ = header, "| ---" <> _ = rule | rows] ->
        [%{kind: :table, header: [header, rule], lines: rows, text: text(lines)} | blocks]

      _ ->
        text = text(lines)
        kind = if text =~ ~r/\A<!--.*-->\z/s, do: :comment, else: :text
        [%{kind: kind, text: text} | blocks]
    end
  end

  defp code([last | rest] = lines) do
    [first | body] = Enum.reverse(rest)
    %{kind: :code, first: first, last: last, lines: body, text: text(lines)}
  end

  defp text(reversed), do: reversed |> Enum.reverse() |> Enum.join("\n")

  # A paragraph that goes on in the next page is one paragraph.
  defp join_pages(pages) do
    for block <- pages |> Enum.reduce([], &join_page/2) |> Enum.reverse() do
      # The texts of the pages, from the last.
      if is_list(block.text), do: %{block | text: text(block.text)}, else: block
    end
  end

  defp join_page([%{kind: :text} = next | rest] = blocks, [%{kind: :text} = last | before] = done) do
    texts = List.wrap(last.text)

    if goes_on?(hd(texts), next.text) do
      pages = last.pages.first..next.pages.last
      Enum.reverse(rest, [%{last | text: [next.text | texts], pages: pages} | before])
    else
      Enum.reverse(blocks, done)
    end
  end

  defp join_page(blocks, done), do: Enum.reverse(blocks, done)

  defp goes_on?(text, next), do: text =~ ~r/[\p{L}\p{N},\-–)]\z/u and next =~ ~r/\A\p{Ll}/u

  # A heading goes with the block below it. `path` holds the headings a block is
  # under, the nearest first.
  defp units([], _path, [], units), do: Enum.reverse(units)

  defp units([], path, headings, units),
    do: units([], path, [], [unit(headings, nil, path) | units])

  defp units([%{kind: :heading} = heading | rest], path, headings, units) do
    path = [heading | Enum.drop_while(path, &(&1.level >= heading.level))]
    units(rest, path, [heading | headings], units)
  end

  defp units([block | rest], path, headings, units),
    do: units(rest, path, [], [unit(headings, block, path) | units])

  defp unit(headings, block, path) do
    blocks = Enum.reverse(headings, List.wrap(block))

    %{
      headings: headings |> Enum.reverse() |> Enum.map(& &1.text),
      block: block,
      # A comment, such as the number of a slide, is under no heading.
      path: if(match?(%{kind: :comment}, block), do: nil, else: titles(path)),
      pages: hd(blocks).pages.first..List.last(blocks).pages.last
    }
  end

  defp titles(path), do: path |> Enum.reverse() |> Enum.map(& &1.title)

  # Cuts the block of a unit in parts that fit, the first one below its headings.
  defp fit(unit, limit) do
    text = join(unit.headings ++ if(unit.block, do: [unit.block.text], else: []))
    size = limit.size.(text)
    titled? = unit.headings != []

    if size <= limit.max or unit.block == nil do
      [part(unit, text, size, titled?)]
    else
      [first | rest] = unit.headings |> join() |> cut_below(unit.block, limit)
      parts = for text <- rest, do: part(unit, text, limit.size.(text), false)
      [part(unit, first, limit.size.(first), titled?) | parts]
    end
  end

  defp cut_below("", block, limit), do: cut(block, limit)

  defp cut_below(headings, block, limit) do
    room = limit.max - limit.size.(headings <> "\n\n")

    if room * 2 >= limit.max do
      [first | rest] = cut(block, %{limit | max: room})
      [join([headings, first]) | rest]
    else
      # Headings that leave no room go on their own.
      [headings | cut(block, limit)]
    end
  end

  defp part(unit, text, size, titled?),
    do: %{text: text, size: size, titled?: titled?, path: unit.path, pages: unit.pages}

  defp join(texts), do: Enum.join(texts, "\n\n")

  # Every part of a table has its header, and every part of some code its fences.
  defp cut(%{kind: :table} = table, limit), do: cut_lines(table.lines, table.header, [], limit)

  defp cut(%{kind: :code} = code, limit),
    do: cut_lines(code.lines, [code.first], [code.last], limit)

  defp cut(block, limit), do: cut_text(block.text, limit)

  defp cut_lines(lines, before, later, limit) do
    room = limit.max - limit.size.(Enum.join(before ++ later, "\n") <> "\n")

    lines
    |> Enum.map(&("\n" <> &1))
    |> gather(%{limit | max: room})
    |> Enum.flat_map(fn part ->
      text = Enum.join(before ++ [String.trim_leading(part, "\n") | later], "\n")
      # A row longer than a whole chunk is text like any other.
      if limit.size.(text) <= limit.max, do: [text], else: cut_text(text, limit)
    end)
  end

  # From the best place to cut to the worst. All of them keep every character.
  @cuts [
    # List items
    ~r/(?=\n\s*(?:[*+-]|\d+[.)]) )/,
    # Sentences
    ~r/(?<=[.!?…])(?=\s)|(?<=[。！？])/u,
    ~r/(?=\n)/,
    ~r/(?=\s)/u
  ]

  defp cut_text(text, limit, cuts \\ @cuts)

  defp cut_text(text, limit, []), do: text |> String.graphemes() |> gather(limit)

  defp cut_text(text, limit, [cut | cuts]) do
    text
    |> String.split(cut)
    |> gather(limit)
    |> Enum.flat_map(fn part ->
      if limit.size.(part) <= limit.max, do: [part], else: cut_text(part, limit, cuts)
    end)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  # Joins neighbours while they fit.
  defp gather(pieces, limit) do
    pieces
    |> Enum.chunk_while(
      {[], 0},
      fn piece, {acc, total} ->
        size = limit.size.(piece)

        if acc != [] and total + size > limit.max,
          do: {:cont, acc, {[piece], size}},
          else: {:cont, {[piece | acc], total + size}}
      end,
      fn {acc, _} -> {:cont, acc, nil} end
    )
    |> Enum.map(&(&1 |> Enum.reverse() |> Enum.join()))
  end

  # A new section starts a new chunk, unless the one before is so short that it
  # says little on its own.
  defp pack(parts, limit) do
    gap = limit.size.("\n\n")

    parts
    |> Enum.chunk_while(
      {[], 0},
      fn part, {acc, total} ->
        full? = total + gap + part.size > limit.max or (part.titled? and total * 4 >= limit.max)

        if acc != [] and full?,
          do: {:cont, Enum.reverse(acc), {[part], part.size}},
          else: {:cont, {[part | acc], total + gap + part.size}}
      end,
      fn
        {[], _} -> {:cont, nil}
        {acc, _} -> {:cont, Enum.reverse(acc), nil}
      end
    )
  end

  defp chunk(parts, paged?) do
    paths = for %{path: path} when path != nil <- parts, do: path

    %{
      text: parts |> Enum.map(& &1.text) |> join(),
      headings: common(paths),
      pages: if(paged?, do: hd(parts).pages.first..List.last(parts).pages.last)
    }
  end

  # The headings that all of a chunk is under.
  def common([]), do: []
  def common(paths), do: Enum.reduce(paths, &common/2)

  defp common([same | a], [same | b]), do: [same | common(a, b)]
  defp common(_, _), do: []
end
