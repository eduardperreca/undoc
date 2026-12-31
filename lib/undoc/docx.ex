defmodule Undoc.Docx do
  @moduledoc false
  # Turns WordprocessingML into HTML nodes and renders those.

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, find: 2, text_of: 1]
  alias Undoc.{Html, Images, Math, Package, Zip}
  alias Undoc.Pdf.Font

  # Properties, field codes and deleted text (tracked changes).
  @skip ~w(rPr pPr tblPr tblGrid trPr tcPr sectPr sdtPr sdtEndPr instrText del moveFrom Fallback)

  def convert(binary, opts) do
    zip = Zip.open(binary, opts[:budget])
    document = Package.main(zip, "word/document.xml")
    rels = Package.rels(zip, document)
    part = &Package.part(rels, &1, "word/#{&1}.xml")

    context = %{
      zip: zip,
      images: opts[:images],
      rels: rels,
      styles: styles(Package.xml(zip, part.("styles"))),
      ordered: ordered(Package.xml(zip, part.("numbering")))
    }

    body = zip |> Package.xml(document) |> child("body")
    markdown = body |> nodes(context) |> Html.render()

    notes =
      for {file, tag, mark} <- [{"footnotes", "footnote", ""}, {"endnotes", "endnote", "e"}],
          path = part.(file),
          # Notes have relationships of their own.
          context = %{context | rels: Package.rels(zip, path)},
          note <- children(Package.xml(zip, path), tag),
          # Separators are stored as notes with a type.
          attr(note, "w:type") in [nil, "normal"],
          text = note |> nodes(context) |> Html.render(),
          text != "",
          do: "[^#{mark}#{attr(note, "w:id")}]: " <> String.replace(text, "\n", "\n    ")

    Enum.join([markdown | notes], "\n\n")
  end

  # %{style_id => %{heading: 1..6 | false | nil, num: numPr | nil}}
  defp styles(xml) do
    own = own_styles(xml)
    Map.new(own, fn {id, style} -> {id, inherit(style, own, 10)} end)
  end

  # What a style doesn't say comes from the one it is based on.
  defp inherit(style, own, left) do
    case own[style.base] do
      base when base == nil or left == 0 ->
        style

      base ->
        base = inherit(base, own, left - 1)
        heading = if style.heading == nil, do: base.heading, else: style.heading
        %{style | heading: heading, num: style.num || base.num}
    end
  end

  defp own_styles(xml) do
    for style <- children(xml, "style"), into: %{} do
      name = style |> child("name") |> attr("w:val") |> to_string() |> String.downcase()
      outline = style |> child(["pPr", "outlineLvl"]) |> attr("w:val")

      heading =
        case {name, outline} do
          {"title", _} -> 1
          {"heading " <> n, _} when n in ~w(1 2 3 4 5 6) -> String.to_integer(n)
          _ -> level(outline)
        end

      num = child(style, ["pPr", "numPr"])
      base = style |> child("basedOn") |> attr("w:val")
      {attr(style, "w:styleId"), %{heading: heading, num: num, base: base}}
    end
  end

  # nil says nothing, and the last level, 9, is that of text.
  defp level(nil), do: nil
  defp level(outline) when outline in ~w(0 1 2 3 4 5), do: String.to_integer(outline) + 1
  defp level(_), do: false

  # The {numId, level} pairs that are numbered rather than bulleted.
  defp ordered(xml) do
    levels =
      for abstract <- children(xml, "abstractNum"), into: %{} do
        levels =
          for level <- children(abstract, "lvl"),
              (level |> child("numFmt") |> attr("w:val")) not in [nil, "bullet", "none"],
              do: level |> attr("w:ilvl") |> String.to_integer()

        {attr(abstract, "w:abstractNumId"), levels}
      end

    for num <- children(xml, "num"),
        level <- Map.get(levels, num |> child("abstractNumId") |> attr("w:val"), []),
        into: MapSet.new(),
        do: {attr(num, "w:numId"), level}
  end

  defp nodes(parent, context), do: parent |> inside(context) |> lists() |> Html.merge()
  defp inside({_, _, children}, context), do: Enum.flat_map(children, &node(&1, context))

  defp node(text, _) when is_binary(text), do: []
  defp node({tag, _, _}, _) when tag in @skip, do: []
  defp node({"p", _, _} = p, context), do: paragraph(p, context)
  defp node({"r", _, _} = run, context), do: run(run, context)
  defp node({"t", _, _} = t, _), do: [text_of(t)]
  defp node({"tab", _, _}, _), do: [" "]

  # ponytail: only of the font Symbol. The signs of Wingdings are left out.
  defp node({"sym", _, _} = sym, _) do
    with "Symbol" <- attr(sym, "w:font"),
         {code, ""} <- sym |> attr("w:char") |> to_string() |> Integer.parse(16) do
      List.wrap(Font.symbol(code))
    else
      _ -> []
    end
  end

  defp node({"noBreakHyphen", _, _}, _), do: ["-"]
  defp node({tag, _, _}, _) when tag in ~w(br cr), do: [{"br", [], []}]
  defp node({"oMathPara", _, _} = math, _), do: [{:raw, "\n\n$$#{Math.latex(math)}$$\n\n"}]
  defp node({"oMath", _, _} = math, _), do: [{:raw, "$#{Math.latex(math)}$"}]
  defp node({"footnoteReference", _, _} = ref, _), do: [{:raw, "[^#{attr(ref, "w:id")}]"}]
  defp node({"endnoteReference", _, _} = ref, _), do: [{:raw, "[^e#{attr(ref, "w:id")}]"}]

  defp node({"hyperlink", _, _} = link, context) do
    href =
      case context.rels[attr(link, "r:id")] do
        {_, target} -> target
        nil -> ""
      end

    [{"a", [{"href", href}], nodes(link, context)}]
  end

  defp node({"tbl", _, _} = table, context) do
    rows =
      for row <- find_rows(table) do
        cells =
          for cell <- children(row, "tc") do
            span = cell |> child(["tcPr", "gridSpan"]) |> attr("w:val")
            {"td", [{"colspan", span || "1"}], nodes(cell, context)}
          end

        # The columns that the row leaves empty at its start.
        case row |> child(["trPr", "gridBefore"]) |> attr("w:val") do
          before when before in [nil, "0"] -> {"tr", [], cells}
          before -> {"tr", [], [{"td", [{"colspan", before}], []} | cells]}
        end
      end

    [{"table", [], rows}]
  end

  defp node({"drawing", _, _} = drawing, context) do
    alt = drawing |> find("docPr") |> List.first() |> attr("descr")

    # A text box can have drawings of its own.
    Enum.flat_map(find(drawing, ["blip", "txbxContent"]), fn
      {"blip", _, _} = blip -> image(context.rels[attr(blip, "r:embed")], alt || "", context)
      text_box -> nodes(text_box, context)
    end)
  end

  # Anything else (sdt, ins, smartTag, AlternateContent...) is a wrapper. The items
  # in it are of the list around it.
  defp node({_, _, _} = other, context), do: inside(other, context)

  defp image(nil, _alt, _context), do: []

  defp image({_, path}, alt, context) do
    text = Images.text(context.images, path, fn -> Zip.read(context.zip, path) end)
    [{"img", [{"src", Path.basename(path)}, {"alt", alt}], []} | Html.answer(text)]
  end

  # Rows can sit inside content controls, but not inside a nested table.
  defp find_rows({_, _, nodes}) do
    Enum.flat_map(nodes, fn
      {"tr", _, _} = row -> [row]
      {tag, _, _} = node when tag in ~w(sdt sdtContent ins) -> find_rows(node)
      _ -> []
    end)
  end

  defp paragraph(p, context) do
    style = context.styles[p |> child(["pPr", "pStyle"]) |> attr("w:val")] || %{}
    num = child(p, ["pPr", "numPr"]) || style[:num]
    id = num |> child("numId") |> attr("w:val")
    # Word has nine levels.
    level = min(String.to_integer(num |> child("ilvl") |> attr("w:val") || "0"), 8)
    content = nodes(p, context)
    outline = p |> child(["pPr", "outlineLvl"]) |> attr("w:val") |> level()
    heading = if outline == nil, do: style[:heading], else: outline

    cond do
      heading -> [{"h#{heading}", [], content}]
      id in [nil, "0"] -> [{"p", [], content}]
      true -> [{:item, level, id, MapSet.member?(context.ordered, {id, level}), content}]
    end
  end

  defp run(run, context) do
    props = child(run, "rPr")

    content = nodes(run, context)
    font = props |> child("rFonts") |> attr("w:ascii")
    content = if font == "Symbol", do: Enum.map(content, &symbols/1), else: content
    raised? = props |> child("vertAlign") |> attr("w:val") == "superscript"

    [{"b", "strong"}, {"i", "em"}, {"strike", "s"}]
    |> Enum.filter(fn {prop, _} -> on?(child(props, prop)) end)
    |> Enum.reduce(if(raised?, do: [{"sup", [], content}], else: content), fn {_, tag}, content ->
      [{tag, [], content}]
    end)
  end

  # Files that were in the old format have the codes of the font in their text.
  defp symbols(text) when is_binary(text),
    do:
      Regex.replace(~r/[\x{F020}-\x{F0FF}]/u, text, fn <<c::utf8>> = sign ->
        Font.symbol(c) || sign
      end)

  defp symbols(node), do: node

  defp on?(nil), do: false
  defp on?(prop), do: attr(prop, "w:val") not in ~w(0 false none)

  # Word has no list element, only paragraphs with a level. Runs of them are
  # nested here. Numbering carries on after an interruption, as it does in Word:
  # `counts` is %{level => %{id => the last number}}.
  def lists(nodes, counts \\ %{})

  def lists([{:item, _, _, _, _} | _] = nodes, counts) do
    {items, rest} = Enum.split_while(nodes, &match?({:item, _, _, _, _}, &1))
    {lists, counts} = nest(items, counts, [])
    lists ++ lists(rest, counts)
  end

  def lists([node | rest], counts), do: [node | lists(rest, counts)]
  def lists([], _counts), do: []

  defp nest([], counts, acc), do: {Enum.reverse(acc), counts}

  defp nest([{:item, level, id, ordered?, _} | _] = items, counts, acc) do
    {same, rest} =
      Enum.split_while(items, fn {:item, l, i, _, _} -> l > level or {l, i} == {level, id} end)

    start = get_in(counts, [level, id]) || 0
    {entries, counts} = entries(same, level, counts, [])
    last = %{id => start + length(entries)}
    counts = Map.update(counts, level, last, &Map.merge(&1, last))
    tag = if ordered?, do: "ol", else: "ul"
    nest(rest, counts, [{tag, [{"start", "#{start + 1}"}], entries} | acc])
  end

  defp entries([], _level, counts, acc), do: {Enum.reverse(acc), counts}

  defp entries([{:item, _, _, _, content} | rest], level, counts, acc) do
    {deeper, rest} = Enum.split_while(rest, fn {:item, l, _, _, _} -> l > level end)
    counts = Map.reject(counts, fn {l, _} -> l > level end)
    {nested, counts} = nest(deeper, counts, [])
    entries(rest, level, counts, [{"li", [], content ++ nested} | acc])
  end
end
