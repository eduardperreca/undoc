defmodule Undoc.Pdf do
  @moduledoc false
  # Extracts the text layer. Each page's drawing operators are run to find out
  # where every string lands, and the positions tell spaces, line breaks and
  # paragraphs apart, since a PDF stores none of those.

  alias Undoc.{Budget, Images}
  alias Undoc.Pdf.{Bidi, Font, Hyphen, Image, Link, Parser, Table}

  # Floats, since whole numbers would grow without end when they are multiplied.
  @identity {1.0, 0.0, 0.0, 1.0, 0.0, 0.0}
  @max_form_depth 8

  def convert(binary, opts) do
    binary |> pages(opts) |> Enum.reject(&(&1 == "")) |> Enum.join("\n\n")
  end

  # One text per page. Blank pages stay, so that the numbers are right.
  def pages(binary, opts) do
    budget = opts[:budget]
    {objects, trailers} = Parser.objects(binary, budget, opts[:password])
    in_map = &Parser.resolve(&1, objects)
    pages = objects |> root(trailers, in_map) |> page_dicts(in_map)
    if pages == [], do: raise(Undoc.Error, reason: {:malformed, :no_pages})

    # The pages are read at the same time. In a table they share the objects, which would
    # be copied to each process otherwise, and the fonts that they find on their way.
    table = :ets.new(:undoc_pdf, [:public, read_concurrency: true])

    try do
      :ets.insert(table, Map.to_list(objects))
      get = &Parser.resolve(&1, table)
      decode = &Parser.decode(&1, budget, get)
      context = %{get: get, decode: decode, images: opts[:images], budget: budget, table: table}
      texts(pages, context)
    after
      :ets.delete(table)
    end
  end

  defp texts(pages, context) do
    # The function that reads images belongs to the caller, and is called from there.
    read = if context.images, do: &Stream.map/2, else: &in_tasks/2

    pages =
      pages
      |> read.(&read_page(&1, context))
      |> Stream.transform(%{}, fn
        {:rtl, runs, edges, images}, votes ->
          # How a file writes brackets is seen in the pages up to this one.
          {runs, votes} = Bidi.brackets(runs, votes)
          {[{:rtl, runs, edges, images}], votes}

        blocks, votes ->
          {[blocks], votes}
      end)
      |> in_tasks(fn
        {:rtl, runs, edges, images} -> runs |> Bidi.non_joiners() |> layout(edges, images)
        blocks -> blocks
      end)
      |> Enum.to_list()

    levels = heading_levels(pages, text_sizes(pages))
    texts = page_texts(pages, levels)

    if Enum.all?(texts, &(&1 == "")), do: raise(Undoc.Error, reason: :no_text)
    texts
  end

  defp read_page(page, context) do
    state = draw(page, context)
    {images, runs} = split_images(state.runs)
    runs = steady(runs)
    runs = page |> links(context) |> Link.mark(runs, context.budget)
    if rtl?(runs), do: {:rtl, runs, state.edges, images}, else: layout(runs, state.edges, images)
  end

  # Like Stream.map/2. A limit on the memory of the caller says nothing about that of the
  # tasks, so who has set one gets the work done in its own process.
  defp in_tasks(items, fun) do
    {_, settings} = Process.info(self(), :garbage_collection)
    if settings[:max_heap_size].size > 0, do: Stream.map(items, fun), else: tasks(items, fun)
  end

  # A task that fails would take the caller down with it, so what goes wrong is raised
  # there.
  defp tasks(items, fun) do
    items
    |> Task.async_stream(
      fn item ->
        # As in Undoc: most of the time would go in making the heap larger.
        Process.flag(:min_heap_size, 100_000)

        try do
          {:ok, fun.(item)}
        catch
          kind, reason -> {kind, reason, __STACKTRACE__}
        end
      end,
      timeout: :infinity
    )
    |> Stream.map(fn
      {:ok, {:ok, result}} -> result
      {:ok, {kind, reason, stack}} -> :erlang.raise(kind, reason, stack)
    end)
  end

  def root(objects, trailers, get) do
    from_trailer =
      for trailer <- Enum.reverse(trailers),
          %{"Pages" => _} = root <- [get.(trailer["Root"])],
          do: root

    List.first(from_trailer) ||
      Enum.find(Map.values(objects), &match?(%{"Type" => {:name, "Catalog"}}, &1)) || %{}
  end

  defp page_dicts(root, get), do: root["Pages"] |> page_tree(%{}, get, %{}) |> elem(0)

  # `seen` holds the nodes with kids, which count once: a tree can loop, or name
  # each branch twice to have millions of pages.
  defp page_tree(ref, inherited, get, seen) do
    with false <- is_map_key(seen, ref), %{} = node <- get.(ref) do
      node = Map.merge(inherited, node)

      case get.(node["Kids"]) do
        kids when is_list(kids) ->
          inherited = Map.take(node, ["Resources", "MediaBox", "CropBox", "Rotate"])
          seen = Map.put(seen, ref, true)
          Enum.flat_map_reduce(kids, seen, &page_tree(&1, inherited, get, &2))

        _ ->
          {[node], seen}
      end
    else
      _ -> {[], seen}
    end
  end

  defp draw(page, context) do
    content =
      page["Contents"]
      |> context.get.()
      |> List.wrap()
      |> Enum.map(context.get)
      |> Enum.filter(&match?({:stream, _, _}, &1))
      |> Enum.map_join("\n", context.decode)

    turned = turned(context.get.(page["Rotate"]))
    context = Map.put(context, :box, page |> box(context.get) |> turn(turned))
    run(content, new_state(context.get.(page["Resources"]), turned, %{}, 0), context)
  end

  # The areas of the page that link to the web, as {address, box}.
  defp links(page, context) do
    matrix = turned(context.get.(page["Rotate"]))

    for {url, corners} <- Link.areas(context.get.(page["Annots"]), context.get),
        area = box(%{"MediaBox" => corners}, context.get),
        do: {url, turn(area, matrix)}
  end

  # A page can be shown on its side, clockwise.
  defp turned(angle) when is_integer(angle) do
    case Integer.mod(angle, 360) do
      90 -> {0.0, -1.0, 1.0, 0.0, 0.0, 0.0}
      180 -> {-1.0, 0.0, 0.0, -1.0, 0.0, 0.0}
      270 -> {0.0, 1.0, -1.0, 0.0, 0.0, 0.0}
      _ -> @identity
    end
  end

  defp turned(_), do: @identity

  defp turn(nil, _matrix), do: nil

  defp turn({left, bottom, right, top}, matrix) do
    {x1, y1} = point({left, bottom}, matrix)
    {x2, y2} = point({right, top}, matrix)
    {min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2)}
  end

  defp new_state(resources, ctm, fonts, depth) do
    %{
      resources: resources,
      ctm: ctm,
      fonts: fonts,
      depth: depth,
      stack: [],
      runs: [],
      # Where each string was drawn, to skip the ones drawn twice.
      shown: %{},
      # Lines drawn on the page, which may be the borders of a table.
      edges: [],
      path: [],
      point: nil,
      tm: @identity,
      line: @identity,
      font: nil,
      size: 1,
      char_space: 0,
      word_space: 0,
      scale: 1,
      leading: 0,
      rise: 0,
      hidden?: false
    }
  end

  defp run(content, state, context) do
    {state, _args} =
      Parser.reduce(content, {state, []}, fn
        {:op, op}, {state, args} -> {op(op, Enum.reverse(args), state, context), []}
        value, {state, args} -> {state, [value | args]}
      end)

    state
  end

  @saved ~w(ctm font size char_space word_space scale leading rise hidden?)a

  defp op("q", _, s, _), do: %{s | stack: [Map.take(s, @saved) | s.stack]}

  defp op("Q", _, %{stack: [saved | stack]} = s, _),
    do: s |> Map.merge(saved) |> Map.put(:stack, stack)

  defp op("cm", [a, b, c, d, e, f], s, _), do: %{s | ctm: multiply({a, b, c, d, e, f}, s.ctm)}
  defp op("BT", _, s, _), do: %{s | tm: @identity, line: @identity}
  defp op("Tm", [a, b, c, d, e, f], s, _), do: move_to(s, {a, b, c, d, e, f})
  defp op("Td", [x, y], s, _), do: next_line(s, x, y)
  defp op("TD", [x, y], s, _), do: next_line(%{s | leading: -y}, x, y)
  defp op("T*", _, s, _), do: next_line(s, 0, -s.leading)
  defp op("TL", [n], s, _), do: %{s | leading: n}
  defp op("Tc", [n], s, _), do: %{s | char_space: n}
  defp op("Tw", [n], s, _), do: %{s | word_space: n}
  defp op("Tz", [n], s, _), do: %{s | scale: n / 100}
  defp op("Ts", [n], s, _), do: %{s | rise: n}
  defp op("Tr", [n], s, _), do: %{s | hidden?: n == 3}
  defp op("Tj", [string], s, context), do: show(s, [string], context.box)
  defp op("TJ", [parts], s, context) when is_list(parts), do: show(s, parts, context.box)

  defp op("'", [string], s, context),
    do: s |> next_line(0, -s.leading) |> show([string], context.box)

  defp op("\"", [word, char, string], s, context),
    do:
      %{s | word_space: word, char_space: char}
      |> next_line(0, -s.leading)
      |> show([string], context.box)

  defp op("Tf", [{:name, name}, size], s, context) do
    ref = resource(s, "Font", name, context)

    fonts = Map.put_new_lazy(s.fonts, ref, fn -> font(ref, context) end)
    %{s | fonts: fonts, font: fonts[ref], size: size}
  end

  # A form is a piece of page content kept apart.
  defp op("Do", [{:name, name}], %{depth: depth} = s, context) when depth < @max_form_depth do
    ref = resource(s, "XObject", name, context)

    case context.get.(ref) do
      {:stream, %{"Subtype" => {:name, "Form"}} = dict, _} = form ->
        ctm =
          case context.get.(dict["Matrix"]) do
            [a, b, c, d, e, f] -> multiply({a, b, c, d, e, f}, s.ctm)
            _ -> s.ctm
          end

        inner = new_state(context.get.(dict["Resources"]) || s.resources, ctm, s.fonts, depth + 1)
        inner = form |> context.decode.() |> run(inner, context)
        %{s | runs: inner.runs ++ s.runs, edges: inner.edges ++ s.edges, fonts: inner.fonts}

      {:stream, %{"Subtype" => {:name, "Image"}}, _} = image when context.images != nil ->
        draw_image(ref, image, s, context)

      _ ->
        s
    end
  end

  defp op("m", [x, y], s, _), do: %{s | point: {x, y}, path: [:move | s.path]}

  defp op("l", [x, y], %{point: {_, _} = from} = s, _),
    do: %{s | point: {x, y}, path: [{:line, from, {x, y}, s.ctm} | s.path]}

  defp op("re", [x, y, w, h], s, _) do
    corners = [{x, y}, {x + w, y}, {x + w, y + h}, {x, y + h}, {x, y}]
    sides = for [a, b] <- Enum.chunk_every(corners, 2, 1, :discard), do: edge(a, b, s.ctm)
    %{s | point: {x, y}, path: [{:box, sides} | s.path]}
  end

  defp op(op, _, s, _) when op in ~w(S s B B* b b*) do
    edges =
      Enum.flat_map(s.path, fn
        {:line, from, to, ctm} -> [edge(from, to, ctm)]
        {:box, sides} -> sides
        :move -> []
      end)

    %{s | edges: Enum.reject(edges, &is_nil/1) ++ s.edges, path: []}
  end

  # Many programs draw a line as a filled box that is very thin.
  defp op(op, _, s, _) when op in ~w(f F f*) do
    edges = for sides <- boxes(s.path), edge = thin(sides), do: edge
    %{s | edges: edges ++ s.edges, path: []}
  end

  defp op("n", _, s, _), do: %{s | path: []}
  defp op(_op, _args, state, _context), do: state

  # Parsed by the first page that needs it. A few bytes can fill one with 65,536
  # characters, so they count. If two pages get here together, both parse it and it
  # counts once: hence the budget of its own.
  defp font(ref, %{table: table} = context) do
    with [] <- :ets.lookup(table, {:font, ref}),
         %{} = dict <- context.get.(ref) do
      left = Budget.left(context.budget)
      budget = Budget.new(left)
      font = Font.load(dict, context.get, &Parser.decode(&1, budget, context.get))

      if :ets.insert_new(table, {{:font, ref}, font}) do
        Budget.spend(context.budget, :read, left - Budget.left(budget))
        size = 16 * (map_size(font.chars) + map_size(font.widths))
        Budget.spend(context.budget, :made, size)
      end

      font
    else
      [{_, font}] -> font
      _ -> nil
    end
  end

  # The sides of what can be a box: a rectangle, or four lines, the last of which may
  # be left out.
  defp boxes(path) do
    path
    |> Enum.chunk_by(&match?({:line, _, _, _}, &1))
    |> Enum.flat_map(fn
      [{:line, _, last, ctm}, _, {:line, first, _, _}] = lines ->
        [[edge(last, first, ctm) | sides(lines)]]

      [{:line, _, _, _}, _, _, _] = lines ->
        [sides(lines)]

      others ->
        for {:box, sides} <- others, do: sides
    end)
  end

  defp sides(lines), do: for({:line, from, to, ctm} <- lines, do: edge(from, to, ctm))

  # An image fills a square of side 1, which the matrix puts on the page. Its text
  # is kept with the runs, to know what was drawn before and after it.
  defp draw_image(ref, stream, s, context) do
    corners = for corner <- [{0, 0}, {1, 0}, {0, 1}, {1, 1}], do: point(corner, s.ctm)
    {left, right} = corners |> Enum.map(&elem(&1, 0)) |> Enum.min_max()
    {bottom, top} = corners |> Enum.map(&elem(&1, 1)) |> Enum.min_max()
    area = %{left: left, right: right, bottom: bottom, top: top}
    load = fn -> Image.load(stream, context.get, context.decode) end

    with true <- overlaps?(area, context.box),
         text when text != "" <- Images.text(context.images, ref, load) do
      %{s | runs: [Map.merge(area, %{image: ref, text: text, angle: {10, 0}}) | s.runs]}
    else
      _ -> s
    end
  end

  defp overlaps?(_area, nil), do: true

  defp overlaps?(area, {left, bottom, right, top}),
    do: area.left < right and area.right > left and area.bottom < top and area.top > bottom

  # {:h, y, left, right} or {:v, x, bottom, top} on the page, nil if slanted.
  defp edge(from, to, ctm) do
    {x1, y1} = point(from, ctm)
    {x2, y2} = point(to, ctm)

    cond do
      abs(y1 - y2) < 1 -> {:h, y1, min(x1, x2), max(x1, x2)}
      abs(x1 - x2) < 1 -> {:v, x1, min(y1, y2), max(y1, y2)}
      true -> nil
    end
  end

  defp point({x, y}, {a, b, c, d, e, f}), do: {a * x + c * y + e, b * x + d * y + f}

  @thin 2.5

  defp thin(sides) do
    if Enum.all?(sides) do
      longest = {kind, _, _, _} = Enum.max_by(sides, &length_of/1)
      across = Enum.find(sides, fn {other, _, _, _} -> other != kind end)
      if across == nil or length_of(across) <= @thin, do: longest
    end
  end

  defp length_of({_, _, from, to}), do: to - from

  defp resource(state, kind, name, context) do
    with %{} = resources <- context.get.(state.resources),
         %{} = entries <- context.get.(resources[kind]),
         do: entries[name]
  end

  defp move_to(state, matrix), do: %{state | tm: matrix, line: matrix}
  defp next_line(state, x, y), do: move_to(state, multiply({1, 0, 0, 1, x, y}, state.line))

  defp multiply({a1, b1, c1, d1, e1, f1}, {a2, b2, c2, d2, e2, f2}) do
    {a1 * a2 + b1 * c2, a1 * b2 + b1 * d2, c1 * a2 + d1 * c2, c1 * b2 + d1 * d2,
     e1 * a2 + f1 * c2 + e2, e1 * b2 + f1 * d2 + f2}
  end

  defp show(%{font: nil} = state, _parts, _box), do: state

  defp show(state, parts, box) do
    {a, b, c, d, x, y} = multiply({1, 0, 0, 1, 0, state.rise}, multiply(state.tm, state.ctm))

    # Distances are measured along the direction the text runs in, so rotated
    # text comes out like any other.
    unit = max(:math.sqrt(a * a + b * b), 1.0e-9)
    {ux, uy} = {a / unit, b / unit}

    pen = %{
      at: {x, y},
      step: {a, b},
      box: box,
      unit: unit,
      x: x * ux + y * uy,
      y: y * ux - x * uy,
      size: max(abs(state.size) * :math.sqrt(c * c + d * d), 0.1),
      angle: {round(ux * 10), round(uy * 10)}
    }

    {twice?, state} = shown(state, parts, pen)

    {offset, runs} =
      Enum.reduce(parts, {0, state.runs}, fn
        {:string, bytes}, acc ->
          state.font |> Font.glyphs(bytes) |> Enum.reduce(acc, &glyph(&1, &2, state, pen))

        kern, {offset, runs} when is_number(kern) ->
          {offset - kern / 1000 * state.size * state.scale, runs}

        _, acc ->
          acc
      end)

    runs = if twice?, do: state.runs, else: runs
    %{state | runs: runs, tm: multiply({1, 0, 0, 1, offset, 0}, state.tm)}
  end

  # Some programs make text bold, or give it a shadow, by drawing it again almost
  # in the same place.
  defp shown(state, parts, pen) do
    {column, row} = {round(pen.x), round(pen.y)}
    # The shadow of a large title is further from it.
    near = min(pen.size * 0.1, 3)
    around = ceil(near)

    places = Map.get(state.shown, parts, %{})

    twice? =
      Enum.any?(
        for(i <- -around..around, j <- -around..around, do: {column + i, row + j}),
        fn key ->
          case places do
            %{^key => {x, y, angle, font}} ->
              angle == pen.angle and font == state.font and abs(x - pen.x) <= near and
                abs(y - pen.y) <= near

            _ ->
              false
          end
        end
      )

    places = Map.put(places, {column, row}, {pen.x, pen.y, pen.angle, state.font})
    {twice?, %{state | shown: Map.put(state.shown, parts, places)}}
  end

  defp glyph({text, width, space?}, {offset, runs}, state, pen) do
    word_space = if space?, do: state.word_space, else: 0
    ink = width / 1000 * state.size * state.scale

    runs =
      if text == "" or not visible?(pen, offset) do
        runs
      else
        run = %{
          text: text,
          x: pen.x + offset * pen.unit,
          y: pen.y,
          width: ink * pen.unit,
          size: pen.size,
          bold?: state.font.bold?,
          angle: pen.angle,
          glyphs: 1,
          hidden?: state.hidden?,
          link: nil,
          letters?: letters?(text)
        }

        add_run(run, runs)
      end

    {offset + ink + (state.char_space + word_space) * state.scale, runs}
  end

  # The letters of a word are one run, so that the layout has less to do and the
  # line of a table can't cut the word. Figures, signs and other scripts are looked
  # at one by one.
  defp add_run(%{letters?: true} = run, [%{letters?: true} = last | runs])
       when run.y == last.y and run.size == last.size and run.angle == last.angle and
              run.bold? == last.bold? and abs(run.x - last.x - last.width) < run.size * 0.1 do
    word = %{
      last
      | text: last.text <> run.text,
        width: run.x + run.width - last.x,
        glyphs: last.glyphs + 1
    }

    [word | runs]
  end

  defp add_run(run, runs), do: [run | runs]

  defp letters?(<<c, rest::binary>>) when c in ?a..?z or c in ?A..?Z,
    do: rest == "" or letters?(rest)

  defp letters?(_), do: false

  # Printers leave notes outside the area of the page that is shown.
  defp visible?(%{box: nil}, _offset), do: true

  defp visible?(%{at: {x, y}, step: {a, b}, box: {left, bottom, right, top}}, offset) do
    {x, y} = {x + offset * a, y + offset * b}
    x >= left - 1 and x <= right + 1 and y >= bottom - 1 and y <= top + 1
  end

  defp box(page, get) do
    with [_, _, _, _] = corners <- get.(page["CropBox"]) || get.(page["MediaBox"]),
         [x1, y1, x2, y2] = corners <- Enum.map(corners, get),
         true <- Enum.all?(corners, &is_number/1) and x1 != x2 and y1 != y2 do
      {min(x1, x2), min(y1, y2), max(x1, x2), max(y1, y2)}
    else
      _ -> nil
    end
  end

  # Takes the images out of the runs, which come last one first, and gives both in
  # order. An image goes between the runs drawn before and after it, and counts
  # once however often a page draws it.
  defp split_images(runs) do
    {images, runs, _count} =
      runs
      |> Enum.reverse()
      |> Enum.reduce({[], [], 0}, fn
        %{image: _} = image, {images, runs, count} ->
          {[Map.put(image, :at, count - 0.5) | images], runs, count}

        run, {images, runs, count} ->
          {images, [run | runs], count + 1}
      end)

    {images |> Enum.reverse() |> Enum.uniq_by(& &1.image), Enum.reverse(runs)}
  end

  # The text that OCR puts over a scan is not shown, and its size is a guess that changes
  # from line to line. What is near the size of most of it gets that size.
  defp steady(runs) do
    case Enum.filter(runs, & &1.hidden?) do
      [] -> runs
      hidden -> hidden |> middle_size() |> then(fn size -> Enum.map(runs, &steady(&1, size)) end)
    end
  end

  defp steady(%{hidden?: true} = run, size) when run.size > size / 1.5 and run.size < size * 1.5,
    do: %{run | size: size}

  defp steady(run, _size), do: run

  defp middle_size(runs) do
    half = (runs |> Enum.map(& &1.glyphs) |> Enum.sum()) / 2

    runs
    |> Enum.sort_by(& &1.size)
    |> Enum.reduce_while(0, fn run, count ->
      if count + run.glyphs >= half, do: {:halt, run.size}, else: {:cont, count + run.glyphs}
    end)
  end

  defp layout(runs, edges, images) do
    all = runs |> powers([]) |> Enum.with_index(fn run, i -> Map.put(run, :at, i) end)
    {runs, tables} = Table.extract(all, edges)
    tables = Link.tables(tables, all, runs)

    runs
    |> Enum.sort_by(& &1.at)
    |> rtl_lines()
    |> blocks()
    |> Enum.concat(tables)
    |> Enum.concat(images)
    |> Enum.sort_by(& &1.at)
    |> reading_order()
  end

  # The sizes of the paragraphs, if there are enough of them: a file full of tables
  # has more text in small notes around them. With space between the lines each one is a
  # block, and the only long ones can be the notes: they have to be a third of what is as
  # long as a line.
  defp text_sizes(pages) do
    # A note that is on every page counts once.
    {blocks, _texts} =
      Enum.flat_map_reduce(pages, MapSet.new(), fn blocks, texts ->
        new = for %{sizes: _, text: text} = block <- blocks, text not in texts, do: block
        {new, Enum.into(new, texts, & &1.text)}
      end)

    long = Enum.filter(blocks, &(byte_size(&1.text) >= 200))

    size = fn blocks, least ->
      for(%{text: t} <- blocks, byte_size(t) >= least, do: byte_size(t))
    end

    long? = length(long) >= 5 and Enum.sum(size.(long, 200)) * 3 >= Enum.sum(size.(blocks, 60))

    for %{sizes: sizes} <- if(long?, do: long, else: blocks), reduce: %{} do
      all -> Map.merge(all, sizes, fn _size, m, n -> m + n end)
    end
  end

  # Titles are set larger than the body, the size most of the document has.
  # Level 1 is the largest title of the first page that has one, which is the
  # title of the document, and smaller sizes follow down to @max_level.
  @heading_ratio 1.12
  @hidden_ratio 1.5
  @max_heading 150
  @max_level 4

  defp heading_levels(_pages, sizes) when sizes == %{}, do: %{body: 0}

  defp heading_levels(pages, sizes) do
    body = body_size(sizes)

    sizes_by_page =
      for blocks <- pages,
          do:
            for(
              {block, next} <- with_next(blocks),
              heading?(block, body) and not label?(block, next),
              do: most_common(block.sizes)
            )

    top = sizes_by_page |> Enum.find([body], &(&1 != [])) |> Enum.max()

    sizes_by_page
    |> List.flatten()
    |> Enum.uniq()
    |> Enum.sort(:desc)
    |> Enum.map_reduce(1, fn size, level ->
      {{size, min(level, @max_level)}, if(size > top, do: level, else: level + 1)}
    end)
    |> elem(0)
    |> Map.new()
    |> then(fn levels ->
      deepest = levels |> Map.values() |> Enum.max(fn -> 0 end)
      levels = Map.merge(levels, %{body: body, bold: min(deepest + 1, @max_level)})
      Map.put(levels, :numbered, numbered_level(pages, levels))
    end)
  end

  # The level of "3 Results", which that of "3.1 Setup" is counted from.
  defp numbered_level(pages, levels) do
    found =
      for blocks <- pages,
          {block, next} <- with_next(blocks),
          heading?(block, levels.body) and not label?(block, next),
          depth(block.text) == 1,
          do: levels[most_common(block.sizes)]

    Enum.min(found, fn -> nil end)
  end

  defp depth(text) do
    case Regex.run(~r/\A\s*((?:\d{1,2}|[A-Z])(?:\.\d{1,2}){0,4})\.?\s+\p{L}/u, text) do
      [_, number] -> length(String.split(number, "."))
      nil -> 0
    end
  end

  # "10" with a small raised number after it is a power. Without a mark "10^19"
  # reads as 1019. Other raised numbers may be footnotes, and stay as they are.
  @exponent ~r/\A[-−–]?\d{1,3}\z/u

  defp powers([], done), do: Enum.reverse(done)

  defp powers([first | rest] = runs, [%{text: "0"} = zero, %{text: "1"} = one | before] = done) do
    if raised?(first, zero) and one.y == zero.y do
      {exponent, rest} = Enum.split_while(runs, &(raised?(&1, zero) and &1.y == first.y))
      text = exponent |> Enum.map_join(& &1.text) |> String.trim()

      if text =~ @exponent and power?(text, Enum.find(before, &(String.trim(&1.text) != ""))),
        do: powers(rest, Enum.reverse([%{first | text: "^" <> first.text} | tl(exponent)], done)),
        else: powers(rest, Enum.reverse(exponent, done))
    else
      powers(rest, [first | done])
    end
  end

  defp powers([run | rest], done), do: powers(rest, [run | done])

  defp raised?(run, base) do
    rise = run.y - base.y
    space = run.x - (base.x + base.width)

    run.angle == base.angle and run.size < base.size * 0.85 and rise > base.size * 0.15 and
      rise < base.size * 0.7 and space > -base.size * 0.2 and space < base.size * 2
  end

  # "10" could end a longer number, or carry a footnote.
  defp power?(_text, %{text: text}) when text in ~w(× · ⋅ ∗ * x = ≈ ∼ ~ < > ≤ ≥), do: true
  defp power?(<<digit, _::binary>>, _before) when digit in ?0..?9, do: false
  defp power?(_text, before), do: before == nil or not (before.text =~ ~r/[\d.,]/)

  # Tables have no sizes. Three lines or more are an address or a paragraph.
  defp heading?(%{sizes: sizes, text: text, angle: {10, 0}} = block, body) do
    ratio = if block.hidden?, do: @hidden_ratio, else: @heading_ratio

    most_common(sizes) > body * ratio and String.length(text) <= @max_heading and
      length(String.split(text, "\n", trim: true)) <= 2 and text =~ ~r/\p{L}{3}/u
  end

  defp heading?(_block, _body), do: false

  # Subtitles are often just bold. A lone bold line may also be a label or a
  # sentence, so only numbered ones count: "3.2 Attention", "A.1. Setup". One
  # that ends in a number is a line of the table of contents.
  @numbered ~r/\A\s*(\d{1,2}|[A-Z]|[IVX]{2,5})(\.\d{1,2}){0,3}\.?\s+\p{Lu}[^\n]*\p{L}{2}[^\n]*[^.:;,\n]\s*\z/u

  defp subheading?(%{bold?: true, text: text, sizes: sizes, angle: {10, 0}}, body) do
    most_common(sizes) >= body and String.length(text) <= @max_heading and
      text =~ @numbered and not (text =~ ~r/\s\d+\s*\z/)
  end

  defp subheading?(_block, _body), do: false

  # Without a number it has to be right above a paragraph, and start where it does.
  # A label such as "Bill to" has only a few words below it.
  @bold_title ~r/\A\s*\p{Lu}[^\n]*\p{L}{2}[^\n]*[^.:;,\n]\s*\z/u
  @max_bold_title 80
  @min_paragraph 120

  defp bold_title?(%{bold?: true, angle: {10, 0}} = block, %{bold?: false} = next, body) do
    title? =
      most_common(block.sizes) >= body and String.length(block.text) <= @max_bold_title and
        block.text =~ @bold_title and not (block.text =~ ~r/\s\d+\s*\z/)

    title? and right_above?(block, next, body) and not heading?(next, body) and
      String.length(next.text) >= @min_paragraph
  end

  defp bold_title?(_block, _next, _body), do: false

  defp right_above?(block, next, body) do
    next.angle == block.angle and abs(next.left - block.left) < body * 2.5 and
      next.top < block.top and block.bottom - next.top < body * 2
  end

  # Many documents set "3" and "3.1" in the same size, and the number tells more.
  defp numbered(block, level, levels) do
    depth = depth(block.text)

    if depth > 1 and levels.numbered,
      do: heading(shown(block), level |> max(levels.numbered + depth - 1) |> min(6)),
      else: heading(shown(block), level)
  end

  # With its links. All that is decided from the text is decided without them.
  defp shown(block), do: block[:linked] || block.text

  # A title goes on one line, but for words split by a hyphen, which `Hyphen` joins.
  @split_word ~r/(?<=\p{L})-\s*\n\s*(?=\p{Ll})|(?<=\p{Lu})-\s*\n\s*(?=\p{Lu})/u

  defp heading(text, level) do
    title =
      text |> String.split(@split_word) |> Enum.map_join("-\n", &Enum.join(String.split(&1), " "))

    String.duplicate("#", level) <> " " <> title
  end

  # Of two sizes with nearly as much text, as the lines of a report and its figures can
  # have, the larger one is no title. In a notice of a few lines it can be, and so it
  # can when it is much larger.
  @min_body 200

  defp body_size(sizes) do
    common = most_common(sizes)
    least = max(sizes[common] * 0.8, @min_body)
    Enum.max([common | for({size, n} <- sizes, n >= least, size <= common * 1.3, do: size)])
  end

  defp most_common(sizes), do: sizes |> Enum.max_by(fn {size, n} -> {n, size} end) |> elem(0)

  # One text per page. The texts of images stay as they were given, and only what
  # is between them is cleaned.
  defp page_texts(pages, levels) do
    parts =
      for {blocks, page} <- Enum.with_index(pages),
          part <- Enum.chunk_by(blocks, &is_map_key(&1, :image)),
          do: {page, part}

    by_page =
      parts
      |> Enum.map(fn {_page, part} -> page_text(part, levels) end)
      |> Bidi.persian()
      |> Hyphen.join()
      |> Enum.zip_with(parts, fn
        _text, {page, [%{image: _} | _] = images} ->
          {page, Enum.map_join(images, "\n\n", & &1.text)}

        text, {page, _blocks} ->
          {page, text}
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    for {_blocks, page} <- Enum.with_index(pages), do: Enum.join(by_page[page] || [], "\n\n")
  end

  # The text of images is not part of the language or the words of a document.
  defp page_text([%{image: _} | _], _levels), do: ""

  defp page_text(blocks, levels) do
    blocks
    |> with_next()
    |> Enum.map_join("\n\n", fn {block, next} ->
      cond do
        label?(block, next) -> shown(block)
        heading?(block, levels.body) -> numbered(block, levels[most_common(block.sizes)], levels)
        subheading?(block, levels.body) -> numbered(block, levels.bold, levels)
        bold_title?(block, next, levels.body) -> heading(shown(block), levels.bold)
        true -> shown(block)
      end
    end)
    # Single spaces, which are most of them, need no replacing.
    |> String.replace(~r/[ \t\x{A0}]{2,}|[\t\x{A0}]/u, " ")
    |> String.replace(~r/ \n ?|\n /, "\n")
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
  end

  defp with_next(blocks), do: Enum.zip(blocks, Enum.drop(blocks, 1) ++ [nil])

  # Large text right above text that is turned is the name of a figure.
  defp label?(%{angle: {10, 0}} = block, %{angle: angle} = next),
    do: angle != {10, 0} and block.bottom > next.bottom

  defp label?(_block, _next), do: false

  # Makes one run of each line that has Hebrew or Arabic in it.
  defp rtl_lines(runs) do
    if rtl?(runs) do
      runs
      |> Enum.chunk_while([], &same_line/2, &{:cont, Enum.reverse(&1), []})
      |> Enum.flat_map(&join_rtl/1)
    else
      runs
    end
  end

  defp same_line(run, []), do: {:cont, [run]}

  defp same_line(run, [last | _] = line) do
    if run.angle == last.angle and abs(run.y - last.y) < max(run.size, last.size) * 0.5,
      do: {:cont, [run | line]},
      else: {:cont, Enum.reverse(line), [run]}
  end

  defp rtl?(runs), do: Enum.any?(runs, &Bidi.rtl?(&1.text))

  defp join_rtl(line),
    do: if(rtl?(line), do: [join(line)], else: line)

  defp join([first | _] = line) do
    left = line |> Enum.map(& &1.x) |> Enum.min()
    right = line |> Enum.map(&(&1.x + &1.width)) |> Enum.max()
    text = Bidi.text(line)

    %{
      first
      | text: text,
        link: Link.line(text, line),
        x: left,
        width: right - left,
        size: line |> Enum.reduce(%{}, &count_size(&2, &1.size, &1.glyphs)) |> most_common(),
        glyphs: 1,
        bold?: Enum.all?(line, & &1.bold?)
    }
  end

  # Groups runs that follow each other closely, with the area they cover.
  defp blocks(runs) do
    {blocks, _last} =
      Enum.reduce(runs, {[], nil}, fn run, {blocks, last} ->
        gap = if last, do: gap(last, run), else: :block
        gap = if gap == "\n" and restyled?(hd(blocks), last, run), do: :block, else: gap

        blocks =
          case {gap, blocks} do
            {:block, _} -> [grow(nil, "", run) | blocks]
            {gap, [block | rest]} -> [grow(block, gap, run) | rest]
          end

        {blocks, run}
      end)

    for block <- Enum.reverse(blocks),
        text = IO.iodata_to_binary(block.text),
        String.trim(text) != "",
        do: small_caps(%{block | text: text, linked: Link.text(block.linked)})
  end

  # Titles in small capitals are large letters and smaller ones: "1 INTRODUCTION".
  # The large ones give the size.
  defp small_caps(%{sizes: sizes, text: text} = block) when map_size(sizes) == 2 do
    {small, large} = sizes |> Map.keys() |> Enum.min_max()

    if small > large * 0.7 and not (text =~ ~r/\p{Ll}/u) and text =~ ~r/\p{Lu}{3}/u,
      do: %{block | sizes: %{large => sizes[small] + sizes[large]}, bold?: true},
      else: block
  end

  defp small_caps(block), do: block

  # Whether a new line looks different from the ones above: a title right above
  # its text, or above a smaller title, or below the end of a sentence.
  defp restyled?(block, last, run) do
    size = most_common(block.sizes)

    (block.bold? and not run.bold?) or
      (run.bold? and not block.bold? and last.text =~ ~r/[.:?!]\s*\z/) or
      max(size, run.size) > min(size, run.size) * 1.05
  end

  defp grow(nil, _gap, run) do
    %{
      text: run.text,
      # The same as {link, text}, last one first.
      linked: [linked(run, "")],
      at: run.at,
      sizes: %{rounded(run.size) => run.glyphs},
      bold?: run.bold?,
      hidden?: run.hidden?,
      angle: run.angle,
      left: run.x,
      right: run.x + run.width,
      bottom: run.y,
      top: run.y + run.size
    }
  end

  defp grow(block, gap, run) do
    %{
      block
      | text: [block.text, gap, run.text],
        linked: [linked(run, gap) | block.linked],
        bold?: block.bold? and (run.bold? or String.trim(run.text) == ""),
        sizes: count_size(block.sizes, rounded(run.size), run.glyphs),
        left: min(block.left, run.x),
        right: max(block.right, run.x + run.width),
        bottom: min(block.bottom, run.y),
        top: max(block.top, run.y + run.size)
    }
  end

  defp linked(%{link: {link, text}}, gap), do: {link, [gap, text]}
  defp linked(run, gap), do: {run.link, [gap, run.text]}

  defp count_size(sizes, size, glyphs), do: Map.update(sizes, size, glyphs, &(&1 + glyphs))

  # To half a point: the same font may come out at 11.96 and 11.95.
  defp rounded(size), do: round(size * 2) / 2

  # Most files draw text in reading order, but some draw a title or a header
  # last, and some a footnote or a footer first. A block moves only to go before
  # what lies right below it, or after what lies right above it, so columns, which
  # don't overlap, stay in the order they were drawn.
  # ponytail: compares all pairs, so very busy pages keep the drawing order. A
  # sweep over sorted blocks would lift the limit.
  @max_sorted_blocks 1000

  defp reading_order(blocks) when length(blocks) > @max_sorted_blocks, do: blocks

  defp reading_order(blocks) do
    indexed = Enum.with_index(blocks)

    above =
      for {block, i} <- indexed, into: %{} do
        {i, for({other, j} <- indexed, above?(other, block), do: j)}
      end

    {early, others} = Enum.split_with(indexed, &early?(&1, indexed, above))

    {order, _placed} =
      Enum.reduce(others ++ early, {[], MapSet.new()}, fn {_, i}, state ->
        place(i, above, state)
      end)

    by_index = Map.new(indexed, fn {block, i} -> {i, block} end)

    early
    |> Enum.reduce(Enum.reverse(order), fn {_, i}, order -> after_above(order, i, above[i]) end)
    |> Enum.map(&by_index[&1])
  end

  # Drawn before something it is below of, and before most of what is higher on the
  # page: it is this block that is out of place, and not what is above it.
  defp early?({block, i}, indexed, above) do
    Enum.any?(above[i], &(&1 > i)) and
      Enum.count(indexed, fn {b, j} -> j > i and b.bottom > block.top end) * 2 > length(indexed)
  end

  defp after_above(order, i, above) do
    order = List.delete(order, i)
    last = order |> Enum.with_index() |> Enum.filter(&(elem(&1, 0) in above)) |> List.last()
    if last, do: List.insert_at(order, elem(last, 1) + 1, i), else: [i | order]
  end

  # Places everything above a block first. "Above" can't loop: each step up
  # raises the baseline.
  defp place(i, above, {order, placed} = state) do
    if MapSet.member?(placed, i) do
      state
    else
      {order, placed} = Enum.reduce(above[i], {order, placed}, &place(&1, above, &2))
      {[i | order], MapSet.put(placed, i)}
    end
  end

  defp above?(a, b) do
    a.angle == b.angle and a.bottom > b.bottom and a.bottom >= b.top - 0.3 * (b.top - b.bottom) and
      a.left < b.right and b.left < a.right
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp gap(last, run) do
    size = max(last.size, run.size)
    drop = abs(last.y - run.y)
    space = run.x - (last.x + last.width)

    cond do
      last.angle != run.angle -> :block
      # Superscripts move less than this.
      drop < size * 0.5 and space > -size -> if space > size * 0.15, do: " ", else: ""
      # From a superscript to a subscript, or the other way.
      drop < size * 1.1 and abs(space) < size * 0.3 -> ""
      drop > size * 1.7 or run.y > last.y + size -> :block
      true -> "\n"
    end
  end
end
