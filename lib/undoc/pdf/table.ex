defmodule Undoc.Pdf.Table do
  @moduledoc false
  # Finds tables on a page, in two ways: from the lines drawn around the cells,
  # and, where there are none, from text that lines up in columns.
  #
  # `extract/2` gives the runs that belong to no table, and one block per table
  # with its Markdown and the area it covers.

  alias Undoc.Pdf.Bidi
  alias Undoc.Table

  # Points that count as touching.
  @snap 3
  # ponytail: a page with more lines than this is a drawing, and pairing them
  # all is quadratic. Index them by position if real tables ever hit it.
  @max_edges 1500

  # Runs have their position along the direction of the text, so a table on its side
  # is like any other once its lines are turned too.
  def extract(runs, edges) do
    runs
    |> Enum.group_by(& &1.angle)
    |> Enum.reduce({[], []}, fn
      {{a, b} = angle, runs}, {others, tables} when a == 0 or b == 0 ->
        {runs, ruled} = ruled(runs, turned(edges, angle))
        {runs, aligned} = aligned(runs)
        {runs ++ others, Enum.map(ruled ++ aligned, &Map.put(&1, :angle, angle)) ++ tables}

      {_slanted, runs}, {others, tables} ->
        {runs ++ others, tables}
    end)
  end

  defp turned(edges, {10, 0}), do: edges
  defp turned(edges, {0, 10}), do: Enum.map(edges, &quarter/1)
  defp turned(edges, {-10, 0}), do: edges |> turned({0, 10}) |> turned({0, 10})
  defp turned(edges, {0, -10}), do: edges |> turned({-10, 0}) |> turned({0, 10})

  defp quarter({:h, y, x1, x2}), do: {:v, y, -x2, -x1}
  defp quarter({:v, x, y1, y2}), do: {:h, -x, y1, y2}

  # Tables with lines. `edges` are {:h, y, x1, x2} and {:v, x, y1, y2}.
  defp ruled(runs, edges) when length(edges) > @max_edges, do: {runs, []}

  defp ruled(runs, edges) do
    edges
    |> Enum.uniq()
    |> components()
    |> Enum.reduce({runs, []}, fn edges, {runs, tables} ->
      with %{} = grid <- grid(edges),
           {inside, outside} = Enum.split_with(runs, &in_grid?(&1, grid)),
           {:ok, table} <- ruled_table(inside, grid) do
        {outside, [table | tables]}
      else
        _ -> {runs, tables}
      end
    end)
  end

  # Groups of lines that touch each other, directly or through others.
  defp components([]), do: []

  defp components([edge | rest]) do
    {component, rest} = connected([edge], rest, [])
    [component | components(rest)]
  end

  defp connected([], rest, component), do: {component, rest}

  defp connected([edge | queue], rest, component) do
    {touching, rest} = Enum.split_with(rest, &touch?(edge, &1))
    connected(touching ++ queue, rest, [edge | component])
  end

  defp touch?({:h, y, x1, x2}, {:v, x, y1, y2}),
    do: within?(x, x1, x2) and within?(y, y1, y2)

  defp touch?({:v, _, _, _} = v, {:h, _, _, _} = h), do: touch?(h, v)

  # Lines are often drawn one cell at a time.
  defp touch?({kind, a, from1, to1}, {kind, b, from2, to2}),
    do: abs(a - b) <= @snap and from1 <= to2 + @snap and from2 <= to1 + @snap

  defp within?(n, from, to), do: n >= from - @snap and n <= to + @snap

  defp grid(edges) do
    {horizontal, vertical} = Enum.split_with(edges, &(elem(&1, 0) == :h))
    # The ends of the lines count too: many tables have no outer border.
    xs = cluster(Enum.map(vertical, &elem(&1, 1)) ++ ends(horizontal))
    ys = Enum.reverse(cluster(Enum.map(horizontal, &elem(&1, 1)) ++ ends(vertical)))

    # One box, or a row of them, is more often a frame than a table.
    if vertical != [] and horizontal != [] and length(xs) >= 3 and length(ys) >= 3,
      do: %{xs: xs, ys: ys, rows: spaces(ys, horizontal), columns: spaces(xs, vertical)}
  end

  # The rows, or the columns, between the positions: the middle of each, and from
  # where to where there is a line before it.
  defp spaces(positions, edges) do
    for [at, next] <- Enum.chunk_every(positions, 2, 1, :discard) do
      {(at + next) / 2,
       for({_, line, from, to} <- edges, abs(line - at) <= @snap, do: {from, to})}
    end
    |> List.to_tuple()
  end

  defp ends([]), do: []

  defp ends(edges) do
    [edges |> Enum.map(&elem(&1, 2)) |> Enum.min(), edges |> Enum.map(&elem(&1, 3)) |> Enum.max()]
  end

  # Positions closer than the snap distance become one, in increasing order.
  defp cluster(positions) do
    positions
    |> Enum.sort()
    |> Enum.reduce([], fn
      position, [last | _] = acc when position - last <= @snap -> acc
      position, acc -> [position | acc]
    end)
    |> Enum.reverse()
  end

  defp in_grid?(run, grid) do
    {x, y} = center(run)

    x > hd(grid.xs) and x < List.last(grid.xs) and
      y < hd(grid.ys) and y > List.last(grid.ys)
  end

  defp center(run), do: {run.x + run.width / 2, run.y + run.size * 0.3}

  defp ruled_table(runs, grid) do
    groups =
      runs
      |> Enum.group_by(fn run ->
        {x, y} = center(run)
        {Enum.count(grid.ys, &(&1 >= y)) - 1, Enum.count(grid.xs, &(&1 <= x)) - 1}
      end)
      |> Enum.group_by(fn {{row, column}, _} -> merged(row, column, grid) end, &elem(&1, 1))
      |> Map.new(fn {position, runs} -> {position, Enum.concat(runs)} end)

    if not Enum.any?(groups, fn {_, runs} -> columns_inside?(runs) end),
      do: groups |> inner_columns() |> ruled_block(grid)
  end

  # "MIN", "TYP" and "MAX" often have no lines between them. Figures beside each other
  # give the columns inside one, if another line has the same.
  defp inner_columns(groups) do
    groups
    |> Enum.group_by(fn {{_, column}, _} -> column end)
    |> Enum.flat_map(&split_column/1)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {position, runs} -> {position, Enum.concat(runs)} end)
  end

  defp split_column({column, groups}) do
    rows = for {{row, _}, runs} <- groups, line <- lines(runs), do: {row, cells(line)}
    lines = Enum.map(rows, &elem(&1, 1))
    several = Enum.filter(lines, &two_cells?/1)
    columns = columns(List.flatten(several ++ Enum.filter(lines, &numbers?/1)))

    if length(several) >= 2 and Enum.any?(several, &numbers?/1) and apart?(several, columns) do
      for {row, line} <- rows,
          cell <- line,
          do: {{row, {column, column(cell, columns)}}, cell.runs}
    else
      for {{row, _}, runs} <- groups, do: {{row, {column, 0}}, runs}
    end
  end

  defp numbers?(line), do: Enum.all?(line, &number?(&1.text))

  # Forms use a few lines to frame whole sections. Their text has columns of
  # its own, which one cell would run together.
  defp columns_inside?(runs), do: Enum.count(lines(runs), &two_cells?(cells(&1))) >= 2

  # The sign of a figure is often set at the other side of its column.
  defp two_cells?([%{text: sign}, %{text: figure}]) when sign in ~w(+ - − – $ €),
    do: not number?(figure)

  defp two_cells?(cells), do: match?([_, _ | _], cells)

  defp ruled_block(groups, grid) do
    texts =
      for {position, runs} <- groups,
          lines =
            for(line <- lines(runs), text = line_text(line), text != "", do: {hd(line).y, text}),
          lines != [],
          into: %{},
          do: {position, lines}

    columns = texts |> Enum.map(fn {{_, column}, _} -> column end) |> Enum.uniq() |> Enum.sort()

    rows =
      texts
      |> Enum.group_by(fn {{row, _}, _} -> row end, fn {{_, column}, lines} -> {column, lines} end)
      |> Enum.sort()
      |> Enum.map(fn {_, cells} -> Map.new(cells) end)
      |> split_rows()
      |> Enum.map(fn cells -> Enum.map(columns, &Map.get(cells, &1, "")) end)

    if length(rows) >= 2 and length(columns) >= 2 and filled?(rows) and telling?(rows, true) do
      {:ok,
       %{
         text: render(rows),
         at: first_at(Enum.flat_map(groups, &elem(&1, 1))),
         left: hd(grid.xs),
         right: List.last(grid.xs),
         bottom: List.last(grid.ys),
         top: hd(grid.ys)
       }}
    end
  end

  # A cell can go on beside the rows below it: reports have all the names in one, and
  # lines under some of the figures only. What a row doesn't take goes to the next one
  # with nothing in that column, or else to the end of the last.
  defp split_rows(rows) do
    {done, below} =
      Enum.reduce(rows, {[], %{}}, fn cells, {done, below} ->
        {ended, below} = Map.split(below, Map.keys(cells))
        bottom = cells |> Map.values() |> Enum.concat() |> Enum.map(&elem(&1, 0)) |> Enum.min()
        {beside, below} = split_at(below, bottom)
        beside = Map.reject(beside, &match?({_, []}, &1))
        {rows, left} = split_row(Map.merge(cells, beside), if(beside == %{}, do: 3, else: 1))

        {Enum.reverse(rows, add_below(done, ended)),
         Map.merge(left, below, fn _, left, below -> left ++ below end)}
      end)

    done |> add_below(below) |> Enum.reverse()
  end

  # The lines of each cell down to a baseline, and those below it.
  defp split_at(cells, y) do
    split =
      Map.new(cells, fn {c, lines} ->
        {c, Enum.split_while(lines, &(elem(&1, 0) >= y - @snap))}
      end)

    {Map.new(split, fn {c, {beside, _}} -> {c, beside} end),
     Map.new(split, fn {c, {_, below}} -> {c, below} end)}
  end

  defp add_below([], _below), do: []

  defp add_below([last | done], below) do
    below = below |> Map.reject(&match?({_, []}, &1)) |> join_texts()
    [Map.merge(last, below, fn _, text, more -> String.trim(text <> " " <> more) end) | done]
  end

  # Reports often draw lines between the columns only. Two columns of figures, with at
  # least as many lines, give the rows: what isn't beside a figure belongs to the next one
  # below. Gives what is below the last one too.
  defp split_row(cells, least) do
    figures =
      for {_, lines} <- cells, length(lines) >= least, Enum.all?(lines, &figure?/1), do: lines

    if match?([_, _ | _], figures),
      do: figures |> Enum.concat() |> Enum.map(&elem(&1, 0)) |> rows_at(cells),
      else: {split_lines(Map.new(cells, fn {c, lines} -> {c, texts(lines)} end)), %{}}
  end

  defp figure?({_y, text}), do: number?(text) or text =~ ~r/\A[-–—.…]+\z/u

  defp rows_at(baselines, cells) do
    baselines
    |> cluster()
    |> Enum.reverse()
    |> Enum.map_reduce(cells, fn y, cells ->
      {beside, below} = split_at(cells, y)
      {join_texts(beside), below}
    end)
  end

  defp texts(lines), do: Enum.map(lines, &elem(&1, 1))

  defp join_texts(cells),
    do: Map.new(cells, fn {c, lines} -> {c, Enum.join(texts(lines), " ")} end)

  # Some tables draw lines around the header only. When all the cells of a row
  # have the same number of lines, those are rows. Two lines may also be one
  # wrapped text, unless a column holds only numbers.
  defp split_lines(cells) do
    counts = cells |> Map.values() |> Enum.map(&length/1) |> Enum.uniq()
    numbers? = Enum.any?(cells, fn {_, lines} -> Enum.all?(lines, &number?/1) end)

    case counts do
      [count] when map_size(cells) >= 2 and (count >= 3 or (count == 2 and numbers?)) ->
        Enum.map(0..(count - 1), &nth_line(cells, &1))

      _ ->
        [join_lines(cells)]
    end
  end

  defp nth_line(cells, i), do: Map.new(cells, fn {c, lines} -> {c, Enum.at(lines, i)} end)
  defp join_lines(cells), do: Map.new(cells, fn {c, lines} -> {c, Enum.join(lines, " ")} end)

  defp number?(text), do: text =~ ~r/\A[-+−–$€£]?\s?\d[\d.,]*%?\z/u

  # Labels of a diagram line up too, but leave most of the grid empty.
  defp filled?(rows) do
    cells = List.flatten(rows)
    Enum.count(cells, &(&1 != "")) * 2 > length(cells)
  end

  # The parts of a formula line up as well, but hold few words and figures.
  # Lines around the cells are a better sign of a table, and its cells can be
  # mostly marks: "X", "-".
  defp telling?(rows, ruled?) do
    filled = rows |> List.flatten() |> Enum.reject(&(&1 == ""))
    telling = Enum.count(filled, &(&1 =~ ~r/\p{L}{3}|\d{3}|\d[.,%]/u))
    telling >= 2 and (ruled? or telling * 4 >= length(filled))
  end

  # A formula with an exponent above it makes two rows, and its brackets open in
  # one cell and close in another.
  defp formula?([_, _] = rows) do
    rows
    |> List.flatten()
    |> Enum.any?(fn cell ->
      Enum.any?([{"(", ")"}, {"[", "]"}], fn {open, close} ->
        length(String.split(cell, open)) != length(String.split(cell, close))
      end)
    end)
  end

  defp formula?(_rows), do: false

  defp drawing?(rows, cells), do: repeated?(rows) or Enum.count(cells, &mixed?/1) >= 2

  # The parts of a drawing have the same labels: "Hash", "Hash", "Hash".
  defp repeated?(rows) do
    same = Enum.count(rows, &match?({[_, _ | _], [_]}, {filled(&1), Enum.uniq(filled(&1))}))
    same * 2 > length(rows)
  end

  # The labels of a drawing are a little above and below each other, and so close that
  # they mix in one line. Marks are smaller: a figure can have one above another.
  defp mixed?(%{runs: runs}) do
    size = runs |> Enum.map(& &1.size) |> Enum.max()

    runs
    |> Enum.filter(&(&1.size > size * 0.85))
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.any?(fn [a, b] ->
      abs(a.y - b.y) > size * 0.1 and b.x < a.x + a.width - size * 0.3
    end)
  end

  defp filled(row), do: Enum.reject(row, &(&1 == ""))

  # Markdown takes the first row as the header. Where the real one is not part
  # of the table, an empty one keeps the figures of the first row out of it.
  defp with_header([first | _] = rows),
    do: if(figures?(first), do: [Enum.map(first, fn _ -> "" end) | rows], else: rows)

  defp figures?(row) do
    # Years are the names of columns, and say nothing in a row that has other figures.
    filled = Enum.reject(row, &(&1 =~ ~r/\A((19|20)\d\d)?\z/))

    figures =
      Enum.count(filled, &(&1 =~ ~r/\A(\D{0,2}\d[\d.,]*([-–]\d+\.\d+|\D{0,2})|[-–—])\z/u))

    # Half is enough: the first cell of a row of data is often its name.
    figures > 0 and figures * 2 >= length(filled)
  end

  # The first column of a Hebrew or Arabic table is the one on the right.
  defp render(rows) do
    rtl? = rows |> List.flatten() |> Enum.join(" ") |> Bidi.mostly_rtl?()
    Table.render(if rtl?, do: Enum.map(rows, &Enum.reverse/1), else: rows)
  end

  defp first_at(runs), do: runs |> Enum.map(& &1.at) |> Enum.min()

  # Where no line separates two cells they are one, named by its top left.
  defp merged(row, column, grid) do
    {y, above} = elem(grid.rows, row)
    {x, before} = elem(grid.columns, column)

    cond do
      column > 0 and not crossed?(before, y) -> merged(row, column - 1, grid)
      row > 0 and not crossed?(above, x) -> merged(row - 1, column, grid)
      true -> {row, column}
    end
  end

  defp crossed?(lines, at), do: Enum.any?(lines, fn {from, to} -> at >= from and at <= to end)

  # Tables without lines: rows of at least three short texts that share columns.
  # Two rows are enough when there are more columns.
  @min_columns 3
  @max_cell 50
  @max_typical_cell 22

  @max_cleared 100

  defp aligned(runs) do
    lines = runs |> lines() |> raised([]) |> Enum.map(&cells/1)

    tables =
      lines
      |> page_columns()
      |> Enum.flat_map(&stretches/1)
      |> Enum.flat_map(&tables/1)

    used = for {_, cells} <- tables, cell <- cells, run <- cell.runs, into: MapSet.new(), do: run

    tables = Enum.map(tables, &elem(&1, 0))
    cleared = Enum.take(tables, @max_cleared)
    {Enum.reject(runs, &(MapSet.member?(used, &1) or blank_in?(&1, cleared))), tables}
  end

  # Spaces left where a table was would join the text above it to the text below.
  # ponytail: looks at every table for every space, so only the first ones count.
  defp blank_in?(run, tables) do
    String.trim(run.text) == "" and
      Enum.any?(tables, fn table ->
        run.y >= table.bottom - @snap and run.y <= table.top and
          run.x >= table.left - @snap and run.x <= table.right + @snap
      end)
  end

  # A table in one column of a page has the text of the next column beside it.
  # Gives the lines of each column apart, and those that go over the whole width
  # together. A stretch without prose on either side is one wide table.
  defp page_columns(lines) do
    case gutters(lines) do
      [] ->
        [lines]

      [{from, to, _starts} | _] = gutters ->
        lines
        |> Enum.chunk_by(fn line -> Enum.any?(line, &(&1.left < from and &1.right > to)) end)
        |> Enum.flat_map(&split_columns(&1, gutters))
    end
  end

  defp split_columns(lines, [{from, to, starts} | _]) do
    cells = List.flatten(lines)
    crossed? = Enum.any?(cells, &(&1.left < from and &1.right > to))
    prose? = Enum.any?(cells, &(prose?(&1) and Enum.any?(starts, fn x -> starts?(&1, x) end)))

    if crossed? or not prose? do
      [lines]
    else
      {left, right} = Enum.split_with(cells, &(&1.left < (from + to) / 2))
      # Lines of the two columns that are a little apart were one line until now.
      for side <- [left, right], side != [] do
        side |> Enum.flat_map(& &1.runs) |> lines() |> raised([]) |> Enum.map(&cells/1)
      end
    end
  end

  # The space between two columns of prose, as {from, to, where the columns start}.
  # ponytail: only the first gutter counts, so with three columns of text a table
  # in the last two is still mixed. Split again on the right side if files need it.
  @min_prose_lines 6

  defp gutters(lines) do
    starts =
      lines
      |> List.flatten()
      |> Enum.filter(&prose?/1)
      |> Enum.group_by(&round(&1.left / @snap))
      |> Enum.filter(fn {_, cells} -> length(cells) >= @min_prose_lines end)
      |> Enum.sort()
      |> Enum.map(fn {_, cells} -> cells end)

    for [left, right] <- Enum.chunk_every(starts, 2, 1, :discard),
        start = right |> Enum.map(& &1.left) |> Enum.min(),
        # Lines over the whole width start where the left column does.
        ends = for(cell <- left, cell.right < start, do: cell.right),
        length(ends) >= @min_prose_lines,
        do: {Enum.max(ends), start, [hd(left).left, start]}
  end

  defp starts?(cell, x), do: abs(cell.left - x) <= @snap

  # Prose is made of words, and long enough to fill a narrow column.
  defp prose?(cell),
    do:
      byte_size(cell.text) >= 28 and String.length(cell.text) >= 28 and
        length(String.split(cell.text, " ")) >= 4

  # Runs on the same baseline, from the top of the page, left to right.
  defp lines(runs) do
    runs
    |> Enum.sort_by(&(-&1.y))
    |> Enum.chunk_while(
      [],
      fn
        run, [] -> {:cont, [run]}
        run, [last | _] = line when last.y - run.y < run.size * 0.4 -> {:cont, [run | line]}
        run, line -> {:cont, line, [run]}
      end,
      fn line -> {:cont, line, []} end
    )
    |> Enum.reject(&(&1 == []))
    |> Enum.map(fn line -> Enum.sort_by(line, & &1.x) end)
  end

  # The text of runs that are on one line, from left to right.
  def line_text(runs) do
    text = if Enum.any?(runs, &Bidi.rtl?(&1.text)), do: Bidi.text(runs), else: ltr_text(runs)
    if tidy?(text), do: text, else: text |> String.replace(~r/\s+/u, " ") |> String.trim()
  end

  # Words of plain letters with one space between them, which most cells are.
  defp tidy?(<<c, " ", d, rest::binary>>) when c in ?!..?~ and d in ?!..?~,
    do: tidy?(<<d, rest::binary>>)

  defp tidy?(<<c, rest::binary>>) when c in ?!..?~, do: tidy?(rest)
  defp tidy?(rest), do: rest == ""

  defp ltr_text([first | rest]) do
    {text, _} =
      Enum.reduce(rest, {[first.text], first}, fn run, {text, last} ->
        space = if run.x - (last.x + last.width) > run.size * 0.15, do: " ", else: ""
        {[text, space, run.text], run}
      end)

    IO.iodata_to_binary(text)
  end

  # Splits a line where the gap is wider than any space between words.
  defp cells(line, gap \\ 1.2) do
    line
    |> spaced()
    |> Enum.chunk_while(
      [],
      fn
        run, [last | _] = cell ->
          if apart?(last, run, gap), do: {:cont, cell(cell), [run]}, else: {:cont, [run | cell]}

        run, [] ->
          {:cont, [run]}
      end,
      fn
        [] -> {:cont, []}
        cell -> {:cont, cell(cell), []}
      end
    )
  end

  # Spaces are left out, since the gap between two words says the same. Where the font
  # doesn't give the width of its letters they seem to overlap, and the space is needed.
  defp spaced([last, space, next | rest]) do
    cond do
      String.trim(last.text) == "" ->
        spaced([space, next | rest])

      String.trim(space.text) != "" ->
        [last | spaced([space, next | rest])]

      space.x > last.x and last.x + last.width > next.x and last.text =~ ~r/\p{L}\z/u and
          next.text =~ ~r/\A\p{L}/u ->
        [last, space | spaced([next | rest])]

      true ->
        spaced([last, next | rest])
    end
  end

  defp spaced(line), do: Enum.reject(line, &(String.trim(&1.text) == ""))

  # Two figures are two cells sooner than two words: nobody justifies them. The currency
  # sign of a figure can be at the other side of its column.
  defp apart?(last, run, gap) do
    space = run.x - (last.x + last.width)

    cond do
      space <= last.size * 0.6 -> false
      String.trim(last.text) in ~w($ € £) and run.text =~ ~r/\A[\d(]/ -> space > last.size * 8
      space > last.size * gap -> true
      true -> last.text =~ ~r/[\d%]\z|\d[KMB]\z/ and run.text =~ ~r/\A([-−]?\d|[$€£])/u
    end
  end

  defp cell([last | _] = reversed) do
    [first | _] = runs = Enum.reverse(reversed)

    %{
      runs: runs,
      text: line_text(runs),
      left: first.x,
      right: last.x + last.width,
      y: first.y,
      size: first.size
    }
  end

  # Small letters above or below a line, such as the mark of a note, are part of it.
  defp raised([a, b | rest], done) do
    cond do
      mark?(a, b) -> raised([Enum.sort_by(a ++ b, & &1.x) | rest], done)
      mark?(b, a) -> raised([Enum.sort_by(a ++ b, & &1.x) | rest], done)
      true -> raised([b | rest], [a | done])
    end
  end

  defp raised(rest, done), do: Enum.reverse(done, rest)

  defp mark?(marks, [run | _] = line) do
    size = line |> Enum.map(& &1.size) |> Enum.max()

    Enum.all?(marks, &(&1.size < size * 0.85)) and abs(hd(marks).y - run.y) < size * 0.7 and
      Enum.all?(marks, fn mark ->
        Enum.any?(line, &(abs(mark.x - &1.x - &1.width) < size * 0.3))
      end)
  end

  # Lines that follow each other closely, with two cells or more, or with a short one
  # between others: the name of a group of rows.
  defp stretches(lines) do
    lines
    |> Enum.chunk_while(
      [],
      fn line, acc ->
        cond do
          not (match?([_, _ | _], line) or label?(line)) ->
            {:cont, acc, []}

          acc == [] or (near?(hd(acc), line) and not title?(line, hd(acc))) ->
            {:cont, [line | acc]}

          true ->
            {:cont, acc, [line]}
        end
      end,
      fn acc -> {:cont, acc, []} end
    )
    |> Enum.map(fn lines ->
      lines
      |> Enum.drop_while(&match?([_], &1))
      |> Enum.reverse()
      |> Enum.drop_while(&match?([_], &1))
    end)
    |> Enum.reject(&(&1 == []))
  end

  defp label?([cell]), do: String.length(cell.text) <= @max_typical_cell
  defp label?(_line), do: false

  # The title of the next table is larger than the rows above it.
  defp title?([cell], [above | _]), do: cell.size > above.size * 1.1
  defp title?(_line, _above), do: false

  # Lines with one cell split a table in pieces. Where some of them are tables, all of
  # the lines may be one, which is better if it holds more of the text.
  defp tables(lines) do
    pieces = lines |> candidates() |> Enum.flat_map(&trimmed_table(&1, false))

    labels = Enum.count(lines, &match?([_], &1))

    # The labels of a chart are mostly alone on their line.
    if pieces != [] and labels > 0 and labels * 2 < length(lines) do
      whole = trimmed_table(lines, true)
      if held(whole) > held(pieces), do: whole, else: pieces
    else
      pieces
    end
  end

  defp held(tables), do: tables |> Enum.map(fn {_, cells} -> length(cells) end) |> Enum.sum()

  # Consecutive lines with two cells or more, close enough to be one table.
  defp candidates(lines) do
    lines
    |> Enum.chunk_while(
      [],
      fn
        [_, _ | _] = line, [] ->
          {:cont, [line]}

        [_, _ | _] = line, [last | _] = acc ->
          if near?(last, line), do: {:cont, [line | acc]}, else: {:cont, acc, [line]}

        _line, acc ->
          {:cont, acc, []}
      end,
      fn acc -> {:cont, acc, []} end
    )
    |> Enum.map(&Enum.reverse/1)
    |> Enum.filter(&(length(&1) >= 2))
  end

  defp near?([above | _], [below | _]), do: above.y - below.y < max(above.size, below.size) * 3.5

  # A title over several columns, or a note below, joins columns that the rest
  # keeps apart. Those lines are left out as text, as few as possible.
  @trims for(top <- 0..6, bottom <- 0..2, do: {top, bottom}) |> Enum.sort_by(&Tuple.sum/1)

  defp trimmed_table(lines, whole?) do
    count = length(lines)

    Enum.find_value(@trims, [], fn {top, bottom} = trim ->
      kept = count - top - bottom
      # Two rows that line up only without their neighbours are a coincidence.
      least = if trim == {0, 0}, do: 2, else: 3

      with true <- kept >= least,
           {above, rest} = Enum.split(lines, top),
           {lines, below} = Enum.split(rest, kept),
           {columns, rows} <- aligned_table(lines, whole?) do
        more = Enum.take_while(below, &row?(&1, columns))
        lines = lines ++ more
        {rows, above} = add_header(rows ++ aligned_rows(more, columns), above, columns)
        cells = List.flatten([above | lines])
        [{aligned_block(rows, cells), cells}]
      else
        _ -> nil
      end
    end)
  end

  # Whether a line that was left out is a row, with one text over several columns.
  defp row?([first | _] = line, columns) do
    places = Enum.map(line, &column(&1, columns))

    length(line) >= @min_columns and short?(line) and hd(places) == 0 and unique?(places) and
      first.right < elem(Enum.at(columns, 1), 0) and
      Enum.all?(line, fn cell ->
        Enum.any?(columns, fn {from, to} -> cell.left < to and cell.right > from end)
      end)
  end

  # Puts the lines above a table over the columns they cover, and joins them to
  # the names of the columns if there are any: "BLEU" above "EN-DE" and "EN-FR"
  # gives "BLEU EN-DE" and "BLEU EN-FR". A line with figures is a row of data
  # that didn't fit, and stays text with what is above it. Gives the lines used.
  @max_header 3

  defp add_header(rows, above, columns) do
    above
    |> Enum.reverse()
    |> Enum.take_while(fn line ->
      not Enum.any?(line, &(&1.text =~ ~r/(?<![\p{L}\d]|\p{L}-)\d|@|\A[-–—]\z/u))
    end)
    |> Enum.take(@max_header)
    |> Enum.reverse()
    |> case do
      [] -> {with_header(rows), []}
      titles -> {grouped(rows, titles, columns), titles}
    end
  end

  # A lone text below the names of the columns names the first group of rows.
  defp grouped(rows, titles, columns) do
    case Enum.split(titles, -1) do
      {[_ | _] = titles, [[_] = group]} ->
        [names | rows] = titled(rows, titles, columns)
        [names | aligned_rows([group], columns) ++ rows]

      _ ->
        titled(rows, titles, columns)
    end
  end

  defp titled(rows, titles, columns) do
    pairs =
      for line <- titles,
          # Titles of neighbouring columns can be closer than cells of data.
          cells = line |> Enum.flat_map(& &1.runs) |> cells(0.6),
          cell <- cells,
          column <- covered(cell, cells -- [cell], columns),
          do: {column, cell.text}

    texts = Enum.group_by(pairs, &elem(&1, 0), &elem(&1, 1))
    {names, rows} = if data?(hd(rows)), do: {nil, rows}, else: {hd(rows), tl(rows)}
    names = names || List.duplicate("", length(columns))

    header =
      for {name, i} <- Enum.with_index(names),
          do: (Map.get(texts, i, []) ++ [name]) |> Enum.join(" ") |> String.trim()

    [header | rows]
  end

  # Under a line of titles, the same text or a dash in each column is no name.
  defp data?([_ | cells] = row) do
    figures?(row) or Enum.any?(row, &(&1 =~ ~r/\A[-–—]\z/u)) or
      match?([_], cells |> Enum.reject(&(&1 == "")) |> Enum.uniq())
  end

  # The columns a title belongs to: the one it is over, or, when it is over more
  # or between two, all those it is centred on that no other title is over.
  defp covered(title, others, columns) do
    indexed = Enum.with_index(columns)

    case touched(title, indexed) do
      [column] ->
        [column]

      touched ->
        taken = Enum.flat_map(others, &touched(&1, indexed))
        free = if touched -- taken == [], do: touched, else: touched -- taken
        centred(title, touched, taken, indexed) || free
    end
  end

  defp touched(title, indexed) do
    over = for {{from, to}, i} <- indexed, title.left < to and title.right > from, do: i

    if over == [] do
      before = for {{_, to}, i} <- indexed, to <= title.left, do: i
      next = for {{from, _}, i} <- indexed, from >= title.right, do: i
      Enum.take(before, -1) ++ Enum.take(next, 1)
    else
      over
    end
  end

  # The widest group of columns with the title in its middle.
  defp centred(title, touched, taken, indexed) do
    middle = (title.left + title.right) / 2
    {least, most} = Enum.min_max(touched)

    groups =
      for {{from, _}, first} <- indexed,
          first <= least,
          {{_, to}, last} <- indexed,
          last >= most,
          abs((from + to) / 2 - middle) <= title.size * 1.5,
          Enum.all?(first..last, &(&1 in touched or &1 not in taken)),
          do: Enum.to_list(first..last)

    Enum.max_by(groups, &length/1, fn -> nil end)
  end

  # `whole?` is for lines that hold a table for sure. Its groups can leave more of the
  # grid empty, and one line can have a text over several columns.
  defp aligned_table(lines, whole?) do
    cells = List.flatten(lines)
    columns = table_columns(lines, whole?)
    share = if whole?, do: 3, else: 2

    # Two texts of a line in one column mean that the columns aren't real, and labels
    # of a diagram leave most of the grid empty.
    table? =
      length(columns) >= @min_columns and length(lines) + length(columns) >= 6 and
        short?(cells) and Enum.count(lines, &(length(&1) >= @min_columns)) >= 2 and
        length(cells) * share > length(lines) * length(columns) and
        apart?(lines, columns)

    with true <- table?,
         rows = aligned_rows(lines, columns),
         true <- telling?(rows, false) and not formula?(rows) and not drawing?(rows, cells) do
      {columns, rows}
    else
      _ -> nil
    end
  end

  defp table_columns(lines, whole?) do
    columns = lines |> List.flatten() |> columns()
    if whole? and not apart?(lines, columns), do: columns(narrow(lines)), else: columns
  end

  # Long texts mean prose set in columns.
  defp short?(cells) do
    lengths = cells |> Enum.map(&String.length(&1.text)) |> Enum.sort()

    List.last(lengths) <= @max_cell and
      Enum.at(lengths, div(length(lengths), 2)) <= @max_typical_cell
  end

  defp apart?(lines, columns),
    do: Enum.all?(lines, fn line -> line |> Enum.map(&column(&1, columns)) |> unique?() end)

  defp unique?(list), do: Enum.uniq(list) == list

  # The cells of all lines but the one with the widest.
  defp narrow(lines) do
    widest =
      Enum.max_by(lines, fn line -> line |> Enum.map(&(&1.right - &1.left)) |> Enum.max() end)

    List.flatten(lines -- [widest])
  end

  # The horizontal ranges that cells cover, overlapping ones joined.
  defp columns(cells) do
    cells
    |> Enum.map(&{&1.left, &1.right})
    |> Enum.sort()
    |> Enum.reduce([], fn
      {left, right}, [{from, to} | rest] when left <= to -> [{from, max(to, right)} | rest]
      range, acc -> [range | acc]
    end)
    |> Enum.reverse()
  end

  # Past the last one only a cell that `narrow/1` left out can be.
  defp column(cell, columns),
    do: Enum.find_index(columns, fn {_, to} -> cell.left <= to end) || length(columns) - 1

  defp aligned_rows(lines, columns) do
    for line <- lines do
      texts = Map.new(line, &{column(&1, columns), &1.text})
      Enum.map(0..(length(columns) - 1), &Map.get(texts, &1, ""))
    end
  end

  defp aligned_block(rows, cells) do
    %{
      text: render(rows),
      at: cells |> Enum.flat_map(& &1.runs) |> first_at(),
      left: cells |> Enum.map(& &1.left) |> Enum.min(),
      right: cells |> Enum.map(& &1.right) |> Enum.max(),
      bottom: cells |> Enum.map(& &1.y) |> Enum.min(),
      top: cells |> Enum.map(&(&1.y + &1.size)) |> Enum.max()
    }
  end
end
