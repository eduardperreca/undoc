defmodule Undoc.Odf do
  @moduledoc false
  # OpenDocument text, sheets and slides, which share most of their elements.
  # Turns them into HTML nodes and renders those, like Undoc.Docx.

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, find: 2, text_of: 1]
  alias Undoc.{Budget, Html, Images, Package, Table, Zip}

  # Deleted text, comments, declarations and the templates of indexes.
  @skip ~w(tracked-changes annotation annotation-end sequence-decls variable-decls
           user-field-decls forms ruby-text notes table-of-content-source
           illustration-index-source table-index-source object-index-source
           user-index-source alphabetical-index-source bibliography-source)
  @shapes ~w(custom-shape rect line polyline polygon path circle ellipse connector caption
             measure regular-polygon)
  @max_columns 16_384
  @max_rows 1_048_576
  # A table in a text has no reason to repeat a cell more than this.
  @max_repeat 100

  def convert(binary, opts) do
    {body, context} = open(binary, opts)

    case body do
      {"text", _, _} -> text(body, context)
      {"spreadsheet", _, _} -> sheets(body, opts[:budget])
      _ -> body |> slides(context) |> Enum.join("\n\n")
    end
  end

  # One text per slide, or nil for documents that have none.
  def pages(binary, opts) do
    {body, context} = open(binary, opts)
    slides(body, context)
  end

  defp open(binary, opts) do
    zip = Zip.open(binary, opts[:budget])

    if zip |> Package.xml("META-INF/manifest.xml") |> find("encryption-data") != [],
      do: raise(Undoc.Error, reason: :encrypted)

    content = zip |> Zip.read!("content.xml") |> Undoc.Xml.parse()
    body = content |> child("body") |> first_element()
    # Styles made by hand, one for each mix of bold and italic, and named ones.
    automatic = content |> child("automatic-styles")
    named = zip |> Package.xml("styles.xml") |> child("styles")

    context = %{
      zip: zip,
      images: opts[:images],
      styles: Map.merge(styles(named, false), styles(automatic, true)),
      lists: Map.merge(list_styles(named), list_styles(automatic)),
      notes: note_marks(body),
      # Whether text counts here, or is only the layout of the XML.
      inline?: false,
      max_repeat: @max_repeat,
      object?: false
    }

    {body, context}
  end

  defp first_element({_, _, nodes}) do
    Enum.find(nodes, fn node ->
      is_tuple(node) and elem(node, 0) in ~w(text spreadsheet presentation drawing)
    end) || raise(Undoc.Error, reason: :unsupported_format)
  end

  # %{{family, name} => %{title?: boolean, tags: ["strong", ...]}}
  defp styles(xml, automatic?) do
    for style <- children(xml, "style"), into: %{} do
      name = attr(style, "style:name")
      family = attr(style, "style:family")
      text = child(style, "text-properties")

      tags =
        for {key, tag, off} <- [
              {"fo:font-weight", "strong", ~w(normal 100 200 300 400 500)},
              {"fo:font-style", "em", ~w(normal)},
              {"style:text-line-through-style", "s", ~w(none)}
            ],
            # The look of a named paragraph style, such as a heading, is no emphasis.
            family == "text" or automatic?,
            value = attr(text, key),
            value not in off,
            do: tag

      title? = "Title" in [name, attr(style, "style:parent-style-name")]
      {{family, name}, %{title?: title?, tags: tags}}
    end
  end

  # %{name => the levels that are numbered rather than bulleted}
  defp list_styles(xml) do
    for style <- children(xml, "list-style"), into: %{} do
      levels =
        for level <- children(style, "list-level-style-number"),
            attr(level, "style:num-format") not in [nil, ""],
            do: attr(level, "text:level")

      {attr(style, "style:name"), levels}
    end
  end

  defp note_marks(body) do
    {marks, _} =
      body
      |> find("note")
      |> Enum.map_reduce({1, 1}, fn note, {foot, ends} ->
        if attr(note, "text:note-class") == "endnote",
          do: {{attr(note, "text:id"), "e#{ends}"}, {foot, ends + 1}},
          else: {{attr(note, "text:id"), "#{foot}"}, {foot + 1, ends}}
      end)

    Map.new(marks)
  end

  # Text

  defp text(body, context) do
    markdown = body |> number_lists() |> nodes(context) |> Html.render()

    notes =
      for note <- find(body, "note"),
          text = note |> child("note-body") |> nodes(context) |> Html.render(),
          text != "",
          do: "[^#{context.notes[attr(note, "text:id")]}]: " <> indent(text)

    Enum.join([markdown | notes], "\n\n")
  end

  defp indent(text), do: String.replace(text, "\n", "\n    ")

  # A list that goes on after a paragraph is written as another list, which
  # refers to the first by its id or its style. Says in each where it starts.
  defp number_lists({tag, attrs, nodes}) do
    {nodes, _counts} = number_lists(nodes, %{})
    {tag, attrs, nodes}
  end

  defp number_lists(nodes, counts) do
    Enum.map_reduce(nodes, counts, fn
      {"list", attrs, items}, counts ->
        style = {:style, attr(attrs, "text:style-name")}
        id = {:id, attr(attrs, "xml:id")}
        first = {"", [], items} |> child("list-item") |> attr("text:start-value")

        before =
          cond do
            first -> integer(first, 1) - 1
            other = attr(attrs, "text:continue-list") -> counts[{:id, other}] || 0
            attr(attrs, "text:continue-numbering") == "true" -> counts[style] || 0
            true -> 0
          end

        last = before + Enum.count(items, &numbered?/1)
        counts = Map.merge(counts, %{style => last, id => last})
        {{"list", [{"start", "#{before + 1}"} | attrs], items}, counts}

      {tag, attrs, nodes}, counts when tag != "p" ->
        {nodes, counts} = number_lists(nodes, counts)
        {{tag, attrs, nodes}, counts}

      other, counts ->
        {other, counts}
    end)
  end

  defp numbered?({"list-item", _, _} = item),
    do: child(item, "p") != nil or child(item, "h") != nil

  defp numbered?(_other), do: false

  defp nodes(nil, _context), do: []

  defp nodes({_, _, children}, context),
    do: children |> Enum.flat_map(&node(&1, context)) |> Html.merge()

  defp node(text, %{inline?: inline?}) when is_binary(text), do: if(inline?, do: [text], else: [])
  defp node({tag, _, _}, _) when tag in @skip, do: []
  defp node({tag, _, _}, _) when tag in ~w(s tab), do: [" "]
  defp node({"line-break", _, _}, _), do: [{"br", [], []}]

  defp node({"p", _, _} = p, context) do
    style = context.styles[{"paragraph", attr(p, "text:style-name")}]
    content = nodes(p, %{context | inline?: true})
    title? = style != nil and (style.title? or attr(p, "text:style-name") == "Title")
    if title?, do: [{"h1", [], content}], else: [{"p", [], emphasis(content, style)}]
  end

  defp node({"h", _, _} = h, context) do
    level = h |> attr("text:outline-level") |> integer(1) |> max(1) |> min(6)
    [{"h#{level}", [], nodes(h, %{context | inline?: true})}]
  end

  defp node({"span", _, _} = span, context) do
    style = context.styles[{"text", attr(span, "text:style-name")}]
    span |> nodes(context) |> emphasis(style)
  end

  defp node({"a", _, _} = link, context),
    do: [{"a", [{"href", attr(link, "xlink:href") || ""}], nodes(link, context)}]

  defp node({"note", _, _} = note, context),
    do: [{:raw, "[^#{context.notes[attr(note, "text:id")]}]"}]

  defp node({"list", _, _} = list, context), do: list(list, context, nil, 1)
  defp node({"table", _, _} = table, context), do: [table(table, context)]
  defp node({"frame", _, _} = frame, context), do: frame(frame, context)

  # Shapes can have a title and a description, which are not shown.
  defp node({tag, attrs, nodes}, context) when tag in @shapes do
    nodes = Enum.reject(nodes, &match?({tag, _, _} when tag in ~w(title desc), &1))
    [{"div", [], nodes({tag, attrs, nodes}, %{context | inline?: false})}]
  end

  # Anything else (section, bookmark, field, shape...) is a wrapper.
  defp node({_, _, _} = other, context), do: nodes(other, context)

  defp emphasis(content, nil), do: content
  defp emphasis(content, style), do: Enum.reduce(style.tags, content, &[{&1, [], &2}])

  # Lists inside others have the style of the outer one.
  defp list(list, context, style, level) do
    style = attr(list, "text:style-name") || style
    tag = if "#{level}" in Map.get(context.lists, style, []), do: "ol", else: "ul"

    items =
      for {kind, _, nodes} <- elem(list, 2), kind in ~w(list-item list-header) do
        Enum.flat_map(nodes, fn
          {"list", _, _} = inner -> list(inner, context, style, level + 1)
          node -> node(node, %{context | inline?: false})
        end)
      end

    if Enum.any?(items, &match?([{<<"h", _>>, _, _} | _], &1)) do
      # Numbered headings can be items of a list.
      Enum.concat(items)
    else
      [{tag, [{"start", attr(list, "start") || "1"}], entries(items, [])}]
    end
  end

  # An item that is only a list belongs to the item above it.
  defp entries([[{tag, _, inner}] | rest], acc) when tag in ~w(ul ol) do
    case acc do
      [{"li", [], content} | acc] ->
        entries(rest, [{"li", [], content ++ [{tag, [{"start", "1"}], inner}]} | acc])

      [] ->
        entries(rest, Enum.reverse(inner))
    end
  end

  defp entries([content | rest], acc), do: entries(rest, [{"li", [], content} | acc])
  defp entries([], acc), do: Enum.reverse(acc)

  defp table(table, %{max_repeat: most} = context) do
    # In a table in a cell nothing repeats, or each level would multiply the last.
    context = %{context | inline?: false, max_repeat: 1}

    rows =
      for row <- rows(table) do
        # A covered cell has nothing: the span of another one covers it.
        cells =
          for cell <- children(row, "table-cell") do
            colspan = attr(cell, "table:number-columns-spanned") || "1"
            rowspan = attr(cell, "table:number-rows-spanned") || "1"
            td = {"td", [{"colspan", colspan}, {"rowspan", rowspan}], nodes(cell, context)}
            copies(td, repeat(cell, "columns", most), context)
          end

        copies({"tr", [], Enum.concat(cells)}, repeat(row, "rows", most), context)
      end

    {"table", [], Enum.concat(rows)}
  end

  # Each copy counts for the limit: a few bytes can ask for 10,000 of a long text.
  defp copies(node, 1, _context), do: [node]

  defp copies(node, times, context) do
    Budget.spend(context.zip.budget, :made, times * :erlang.external_size(node))
    List.duplicate(node, times)
  end

  # Rows can be in groups, but those of a table in a cell are not of this one.
  defp rows({_, _, nodes}) do
    Enum.flat_map(nodes, fn
      {"table-row", _, _} = row ->
        [row]

      {tag, _, _} = group when tag in ~w(table-header-rows table-rows table-row-group) ->
        rows(group)

      _ ->
        []
    end)
  end

  defp repeat(node, what, most),
    do: node |> attr("table:number-#{what}-repeated") |> integer(1) |> max(1) |> min(most)

  defp integer(text, default) do
    case Integer.parse(text || "") do
      {n, _} -> n
      :error -> default
    end
  end

  # A frame holds the same thing in several ways, the best one first.
  defp frame(frame, context) do
    object = child(frame, "object")
    embedded = object && object(attr(object, "xlink:href") || "", context)

    cond do
      embedded not in [nil, []] -> embedded
      table = child(frame, "table") -> [table(table, context)]
      box = child(frame, "text-box") -> nodes(box, %{context | inline?: false})
      true -> image(children(frame, "image"), frame, context)
    end
  end

  # Charts keep their data as a table, and formulas the text they were typed as. An
  # object in the table of a chart could be the chart itself.
  defp object(_href, %{object?: true}), do: []

  defp object(href, context) do
    path = Path.join(String.trim_leading(href, "./"), "content.xml")

    case Package.xml(context.zip, path) do
      {"math", _, _} = math ->
        for formula <- math |> find("annotation") |> Enum.take(1),
            do: {"code", [], [text_of(formula)]}

      nil ->
        []

      content ->
        chart = child(content, ["body", "chart", "chart"])
        context = %{context | object?: true}
        title = chart |> child("title") |> text_of() |> String.trim()
        heading = if title == "", do: "Chart", else: "Chart: " <> title

        for table <- children(chart, "table"),
            node <- [{"h3", [], [heading]}, table(table, context)],
            do: node
    end
  end

  defp image([], _frame, _context), do: []

  defp image([first | _] = images, frame, context) do
    alt = [child(frame, "desc"), child(frame, "title")] |> Enum.map(&text_of/1)
    alt = Enum.find(alt, "", &(String.trim(&1) != ""))

    text =
      Enum.find_value(images, "", fn image ->
        path = image |> attr("xlink:href") |> to_string() |> String.trim_leading("./")
        text = Images.text(context.images, path, fn -> Zip.read(context.zip, path) end)
        if text != "", do: text
      end)

    href = attr(first, "xlink:href") || ""
    src = if href =~ ~r/\Ahttps?:/i, do: href, else: Path.basename(href)
    [{"img", [{"src", src}, {"alt", alt}], []} | Html.answer(text)]
  end

  # Slides

  defp slides(body, context) do
    for {page, number} <- body |> children("page") |> Enum.with_index(1) do
      content = page |> shapes(context) |> Html.render()

      notes =
        for frame <- page |> child("notes") |> children("frame"),
            attr(frame, "presentation:class") == "notes",
            text = frame |> child("text-box") |> nodes(context) |> Html.render(),
            text != "",
            do: "\n\n### Notes:\n" <> text

      "<!-- Slide number: #{number} -->\n#{content}#{notes}"
    end
  end

  # The title first, then top to bottom and left to right.
  defp shapes({_, _, nodes}, context) do
    nodes
    |> Enum.filter(&is_tuple/1)
    |> Enum.sort_by(&{not title?(&1), length_of(&1, "svg:y"), length_of(&1, "svg:x")})
    |> Enum.flat_map(fn
      {"g", _, _} = group -> shapes(group, context)
      shape -> if title?(shape), do: title(shape, context), else: node(shape, context)
    end)
  end

  defp title?(shape), do: attr(shape, "presentation:class") == "title"
  defp title(shape, context), do: [{"h1", [], shape |> child("text-box") |> nodes(context)}]

  # "2.5cm". A document uses one unit.
  defp length_of(shape, key) do
    case Float.parse(attr(shape, key) || "") do
      {n, _} -> n
      :error -> 0.0
    end
  end

  # Sheets

  defp sheets(body, budget) do
    body
    |> children("table")
    |> Enum.map_join("\n\n", fn sheet ->
      rows = sheet |> rows() |> Enum.flat_map(&sheet_row(&1, budget))
      Table.sheet(attr(sheet, "table:name"), rows, budget)
    end)
  end

  # Rows and cells say how often they repeat, up to the end of the sheet when they
  # are empty. A few bytes could ask for a huge table, so that is counted.
  defp sheet_row(row, budget) do
    {cells, _column} =
      row
      |> elem(2)
      |> Enum.filter(&match?({tag, _, _} when tag in ~w(table-cell covered-table-cell), &1))
      |> Enum.reduce({%{}, 1}, fn cell, {acc, column} ->
        times = min(repeat(cell, "columns", @max_columns), max(@max_columns - column + 1, 1))
        text = cell |> value() |> String.trim()

        if text == "" do
          {acc, column + times}
        else
          Budget.spend(budget, :made, times * (byte_size(text) + 3))
          {Enum.reduce(column..(column + times - 1), acc, &Map.put(&2, &1, text)), column + times}
        end
      end)

    if cells == %{} do
      []
    else
      size = Enum.sum(for {_, text} <- cells, do: byte_size(text) + 3)
      times = repeat(row, "rows", @max_rows)
      Budget.spend(budget, :made, size * (times - 1))
      List.duplicate(cells, times)
    end
  end

  defp value(cell) do
    case attr(cell, "office:value-type") || attr(cell, "calcext:value-type") do
      "float" -> attr(cell, "office:value") || shown(cell)
      "date" -> cell |> attr("office:date-value") |> to_string() |> String.replace("T", " ")
      "boolean" -> cell |> attr("office:boolean-value") |> to_string() |> String.upcase()
      _ -> shown(cell)
    end
  end

  defp shown(cell), do: cell |> children("p") |> Enum.map_join("\n", &plain/1)

  defp plain(text) when is_binary(text), do: text
  defp plain({tag, _, _}) when tag in ~w(s tab line-break), do: " "
  defp plain({tag, _, _}) when tag in @skip, do: ""
  defp plain({_, _, nodes}), do: Enum.map_join(nodes, &plain/1)
end
