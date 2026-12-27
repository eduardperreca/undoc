defmodule Undoc.Pdf do
  @moduledoc false
  # Extracts the text layer. Each page's drawing operators are run to find out
  # where every string lands, and the positions tell spaces, line breaks and
  # paragraphs apart, since a PDF stores none of those.

  alias Undoc.Pdf.{Font, Parser}

  @identity {1, 0, 0, 1, 0, 0}
  @max_form_depth 8

  def convert(binary, opts) do
    binary |> pages(opts) |> Enum.reject(&(&1 == "")) |> Enum.join("\n\n")
  end

  # One text per page. Blank pages stay, so that the numbers are right.
  def pages(binary, opts) do
    objects = Parser.objects(binary, opts[:max_size])
    get = fn value -> resolve(value, objects, 0) end
    decode = &Parser.decode(&1, opts[:max_size])

    streams =
      for {:stream, %{"Type" => {:name, "XRef"}} = dict, _} <- Map.values(objects), do: dict

    trailers = Parser.trailers(binary) ++ streams
    if Enum.any?(trailers, & &1["Encrypt"]), do: raise(Undoc.Error, reason: :encrypted)

    pages = objects |> root(trailers, get) |> page_dicts(get)
    if pages == [], do: raise(Undoc.Error, reason: {:malformed, :no_pages})

    context = %{get: get, decode: decode}

    # Fonts are shared between pages, and parsing them is most of the work.
    {texts, _fonts} =
      Enum.map_reduce(pages, %{}, fn page, fonts ->
        {runs, fonts} = page_runs(page, context, fonts)
        {runs |> Enum.reverse() |> layout(), fonts}
      end)

    if Enum.all?(texts, &(&1 == "")), do: raise(Undoc.Error, reason: :no_text)
    texts
  end

  defp resolve({:ref, number}, objects, depth) when depth < 32,
    do: resolve(objects[number], objects, depth + 1)

  defp resolve({:ref, _}, _objects, _depth), do: nil
  defp resolve(value, _objects, _depth), do: value

  defp root(objects, trailers, get) do
    from_trailer =
      for trailer <- Enum.reverse(trailers),
          %{"Pages" => _} = root <- [get.(trailer["Root"])],
          do: root

    List.first(from_trailer) ||
      Enum.find(Map.values(objects), &match?(%{"Type" => {:name, "Catalog"}}, &1)) || %{}
  end

  defp page_dicts(root, get), do: page_tree(root["Pages"], %{}, get, [])

  # `seen` holds the ancestors, so a tree that loops ends.
  defp page_tree(ref, inherited, get, seen) do
    with false <- ref in seen, %{} = node <- get.(ref) do
      node = Map.merge(inherited, node)

      case get.(node["Kids"]) do
        kids when is_list(kids) ->
          seen = [ref | seen]
          Enum.flat_map(kids, &page_tree(&1, Map.take(node, ["Resources"]), get, seen))

        _ ->
          [node]
      end
    else
      _ -> []
    end
  end

  defp page_runs(page, context, fonts) do
    content =
      page["Contents"]
      |> context.get.()
      |> List.wrap()
      |> Enum.map(context.get)
      |> Enum.filter(&match?({:stream, _, _}, &1))
      |> Enum.map_join("\n", context.decode)

    state = new_state(page["Resources"], @identity, fonts, 0)
    state = run(content, state, context)
    {state.runs, state.fonts}
  end

  defp new_state(resources, ctm, fonts, depth) do
    %{
      resources: resources,
      ctm: ctm,
      fonts: fonts,
      depth: depth,
      stack: [],
      runs: [],
      tm: @identity,
      line: @identity,
      font: nil,
      size: 1,
      char_space: 0,
      word_space: 0,
      scale: 1,
      leading: 0,
      rise: 0
    }
  end

  defp run(content, state, context) do
    {state, _args} =
      content
      |> Parser.tokens()
      |> Enum.reduce({state, []}, fn
        {:op, op}, {state, args} -> {op(op, Enum.reverse(args), state, context), []}
        value, {state, args} -> {state, [value | args]}
      end)

    state
  end

  @saved ~w(ctm font size char_space word_space scale leading rise)a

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
  defp op("Tj", [string], s, _), do: show(s, [string])
  defp op("TJ", [parts], s, _) when is_list(parts), do: show(s, parts)
  defp op("'", [string], s, _), do: s |> next_line(0, -s.leading) |> show([string])

  defp op("\"", [word, char, string], s, _),
    do: %{s | word_space: word, char_space: char} |> next_line(0, -s.leading) |> show([string])

  defp op("Tf", [{:name, name}, size], s, context) do
    ref = resource(s, "Font", name, context)

    fonts =
      Map.put_new_lazy(s.fonts, ref, fn ->
        case context.get.(ref) do
          %{} = dict -> Font.load(dict, context.get, context.decode)
          _ -> nil
        end
      end)

    %{s | fonts: fonts, font: fonts[ref], size: size}
  end

  # A form is a piece of page content kept apart. Images have no text.
  defp op("Do", [{:name, name}], %{depth: depth} = s, context) when depth < @max_form_depth do
    case context.get.(resource(s, "XObject", name, context)) do
      {:stream, %{"Subtype" => {:name, "Form"}} = dict, _} = form ->
        ctm =
          case context.get.(dict["Matrix"]) do
            [a, b, c, d, e, f] -> multiply({a, b, c, d, e, f}, s.ctm)
            _ -> s.ctm
          end

        inner = new_state(dict["Resources"] || s.resources, ctm, s.fonts, depth + 1)
        inner = form |> context.decode.() |> run(inner, context)
        %{s | runs: inner.runs ++ s.runs, fonts: inner.fonts}

      _ ->
        s
    end
  end

  defp op(_op, _args, state, _context), do: state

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

  defp show(%{font: nil} = state, _parts), do: state

  defp show(state, parts) do
    Enum.reduce(parts, state, fn
      {:string, bytes}, state ->
        state.font |> Font.glyphs(bytes) |> Enum.reduce(state, &glyph/2)

      kern, state when is_number(kern) ->
        advance(state, -kern / 1000 * state.size * state.scale)

      _, state ->
        state
    end)
  end

  defp glyph({text, width, space?}, state) do
    word_space = if space?, do: state.word_space, else: 0
    ink = width / 1000 * state.size * state.scale
    {a, b, c, d, x, y} = multiply({1, 0, 0, 1, 0, state.rise}, multiply(state.tm, state.ctm))

    # Distances are measured along the direction the text runs in, so rotated
    # text comes out like any other.
    unit = max(:math.sqrt(a * a + b * b), 1.0e-9)
    {ux, uy} = {a / unit, b / unit}
    height = abs(state.size) * :math.sqrt(c * c + d * d)

    run = %{
      text: text,
      x: x * ux + y * uy,
      y: y * ux - x * uy,
      width: ink * unit,
      size: max(height, 0.1),
      angle: {round(ux * 10), round(uy * 10)}
    }

    state = if text == "", do: state, else: %{state | runs: [run | state.runs]}
    advance(state, ink + (state.char_space + word_space) * state.scale)
  end

  defp advance(state, x), do: %{state | tm: multiply({1, 0, 0, 1, x, 0}, state.tm)}

  defp layout(runs) do
    runs
    |> blocks()
    |> reading_order()
    |> Enum.map_join("\n\n", & &1.text)
    |> String.replace(~r/[ \t\x{A0}]+/u, " ")
    |> String.replace(~r/ ?\n ?/, "\n")
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
  end

  # Groups runs that follow each other closely, with the area they cover.
  defp blocks(runs) do
    {blocks, _last} =
      Enum.reduce(runs, {[], nil}, fn run, {blocks, last} ->
        gap = if last, do: gap(last, run), else: :block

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
        do: %{block | text: text}
  end

  defp grow(nil, _gap, run) do
    %{
      text: run.text,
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
        left: min(block.left, run.x),
        right: max(block.right, run.x + run.width),
        bottom: min(block.bottom, run.y),
        top: max(block.top, run.y + run.size)
    }
  end

  # Most files draw text in reading order, but some draw a title or a header
  # last. A block moves only to go before what lies right below it, so columns,
  # which don't overlap, stay in the order they were drawn.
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

    {order, _placed} =
      Enum.reduce(indexed, {[], MapSet.new()}, fn {_, i}, state -> place(i, above, state) end)

    by_index = Map.new(indexed, fn {block, i} -> {i, block} end)
    order |> Enum.reverse() |> Enum.map(&by_index[&1])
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
