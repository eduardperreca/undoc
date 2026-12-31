defmodule Undoc.Rtf do
  @moduledoc false
  # Rich Text Format. Turns it into the nodes that `Undoc.Html` renders.
  #
  # The file is read once from start to end. `g` is what a group, `{...}`, can change
  # and gives back when it closes. `s` is the rest: `s.doc` is the text so far, and
  # notes and text boxes have one of their own.

  alias Undoc.{Charset, Docx, Html}
  alias Undoc.Pdf.Font

  @plain %{bold: false, italic: false, strike: false, raised: false, hidden: false}
  @paragraph %{style: nil, outline: nil, list: nil, level: 0, table?: false}
  @empty %{runs: [], cell: [], cells: [], rows: [], blocks: []}

  # Groups with nothing to read. So are those that start with `\*`, unless known here.
  @skip ~w(colortbl pict header headerl headerr headerf footer footerl footerr footerf listtext
           pntxta pntxtb xe tc tcn filetbl revtbl nonshppict nonesttables shprslt sp
           leveltext levelnumbers listname ftnsep ftnsepc ftncn aftnsep aftnsepc aftncn
           template private)
  @starred ~w(fldinst shpinst listtable listoverridetable pn ud)

  @symbols %{
    "tab" => " ",
    "emspace" => " ",
    "enspace" => " ",
    "qmspace" => " ",
    "emdash" => "—",
    "endash" => "–",
    "bullet" => "•",
    "lquote" => "‘",
    "rquote" => "’",
    "ldblquote" => "“",
    "rdblquote" => "”"
  }

  # From the charset of a font to its code page. 0 is Western European, and 1 is the
  # default of the file.
  @charsets %{
    0 => 1252,
    77 => 10_000,
    128 => 932,
    129 => 949,
    134 => 936,
    136 => 950,
    161 => 1253,
    162 => 1254,
    163 => 1258,
    177 => 1255,
    178 => 1256,
    186 => 1257,
    204 => 1251,
    222 => 874,
    238 => 1250,
    255 => 850
  }

  def convert(binary, opts) do
    s = parse(binary, opts)
    notes = for {n, blocks} <- Enum.reverse(s.notes), do: note(n, render(blocks))
    Enum.join([render(s.doc.blocks) | notes], "\n\n")
  end

  # {title, author, created, modified}
  def info(binary, opts) do
    info = parse(binary, opts).info
    {info["title"], info["author"], time(info["creatim"]), time(info["revtim"])}
  end

  defp note(n, text), do: "[^#{n}]: " <> String.replace(text, "\n", "\n    ")
  defp render(blocks), do: blocks |> Enum.reverse() |> Docx.lists() |> Html.render()

  defp time(%{"yr" => year} = time) do
    [month, day, hour, minute, second] =
      for {key, default} <- [{"mo", 1}, {"dy", 1}, {"hr", 0}, {"min", 0}, {"sec", 0}],
          do: Map.get(time, key, default)

    case NaiveDateTime.new(year, month, day, hour, minute, second) do
      {:ok, time} -> time
      _ -> nil
    end
  end

  defp time(_), do: nil

  defp parse(binary, opts) do
    g = %{
      dest: :body,
      text: @plain,
      paragraph: @paragraph,
      font: nil,
      href: nil,
      # How many characters after a \u say the same for old programs.
      fallback: 1,
      # What to do with `s.doc` when the group closes.
      closes: nil
    }

    s = %{
      doc: @empty,
      outer: [],
      notes: [],
      count: 0,
      # Text that waits to be decoded: bytes in a charset, or units of UTF-16.
      pending: {:bytes, ""},
      skip: 0,
      charset: opts[:charset] || "windows1252",
      fonts: %{},
      # The fonts that have "μ" in the place of "m".
      symbols: %{},
      font: nil,
      default_font: nil,
      styles: %{},
      lists: %{},
      levels: [],
      list: nil,
      overrides: %{},
      # Its kind, its number among such lists, and what stands before the item.
      old_list: nil,
      old_count: 0,
      label: "",
      edges: [],
      left: 0,
      merged?: false,
      field: "",
      info: %{}
    }

    {g, s} = read(binary, g, [], s)
    finish(g, flush(g, s))
  end

  defp read("", g, [], s), do: {g, s}
  # A file that was cut: what is open ends here.
  defp read("", g, stack, s), do: read("}", g, stack, s)

  defp read("{" <> rest, g, stack, s),
    do: read(rest, %{g | closes: nil}, [g | stack], %{flush(g, s) | skip: 0})

  defp read("}" <> rest, g, stack, s) do
    s = close(g, %{flush(g, s) | skip: 0})

    case stack do
      # What comes after the first group is not part of the document.
      [g] -> {g, s}
      [g | stack] -> read(rest, g, stack, s)
      [] -> read(rest, g, [], s)
    end
  end

  defp read(<<"\\'", hex::binary-2, rest::binary>>, g, stack, s) do
    case Integer.parse(hex, 16) do
      {byte, ""} -> read(rest, g, stack, bytes(<<byte>>, g, s))
      _ -> read(rest, g, stack, s)
    end
  end

  defp read(<<"\\", c, _::binary>> = binary, g, stack, s) when c in ?a..?z or c in ?A..?Z do
    <<"\\", binary::binary>> = binary
    {name, rest} = split(binary, &(&1 in ?a..?z or &1 in ?A..?Z))
    {number, rest} = number(rest)
    rest = with " " <> rest <- rest, do: rest

    cond do
      # Raw bytes, which can have braces in them.
      name == "bin" ->
        size = min(max(number || 0, 0), byte_size(rest))
        read(binary_part(rest, size, byte_size(rest) - size), g, stack, s)

      s.skip > 0 ->
        read(rest, g, stack, %{s | skip: s.skip - 1})

      g.dest == :skip ->
        read(rest, g, stack, s)

      true ->
        {g, s} = word(name, number, g, s)
        read(rest, g, stack, s)
    end
  end

  defp read("\\*" <> rest, g, stack, s) do
    {name, _} = rest |> String.trim_leading() |> after_slash() |> split(&(&1 in ?a..?z))
    # A text box is in a group of its own that starts this way.
    g = if name in @starred, do: g, else: %{g | dest: :skip}
    read(rest, g, stack, s)
  end

  defp read(<<"\\", c, rest::binary>>, g, stack, s) do
    cond do
      c in ~c"\\{}" -> read(rest, g, stack, bytes(<<c>>, g, s))
      c == ?~ -> read(rest, g, stack, bytes(" ", g, s))
      c == ?_ -> read(rest, g, stack, bytes("-", g, s))
      c in ~c"\r\n" and g.dest == :body -> read(rest, g, stack, end_paragraph(g, flush(g, s)))
      true -> read(rest, g, stack, s)
    end
  end

  # A line of the file is not one of the text.
  defp read(<<c, rest::binary>>, g, stack, s) when c in ~c"\r\n\\\0", do: read(rest, g, stack, s)

  defp read(binary, g, stack, s) do
    {text, rest} = split(binary, &(&1 not in ~c"\\{}\r\n\0"))
    read(rest, g, stack, bytes(text, g, s))
  end

  defp after_slash("\\" <> rest), do: rest
  defp after_slash(rest), do: rest

  defp split(binary, fun), do: split(binary, fun, 0)

  defp split(binary, fun, n) do
    case binary do
      <<_::binary-size(^n), c, _::binary>> ->
        if fun.(c), do: split(binary, fun, n + 1), else: cut(binary, n)

      _ ->
        cut(binary, n)
    end
  end

  defp cut(binary, n),
    do: {binary_part(binary, 0, n), binary_part(binary, n, byte_size(binary) - n)}

  defp number("-" <> rest) do
    case number(rest) do
      {nil, _} -> {nil, "-" <> rest}
      {number, rest} -> {-number, rest}
    end
  end

  # A number with a million digits would take minutes to read.
  defp number(binary) do
    case split(binary, &(&1 in ?0..?9)) do
      {"", rest} -> {nil, rest}
      {digits, rest} when byte_size(digits) <= 10 -> {String.to_integer(digits), rest}
      {_, rest} -> {0, rest}
    end
  end

  ## Text

  defp bytes(_, %{dest: :skip}, s), do: s

  defp bytes(bytes, g, %{skip: skip} = s) when skip > 0 do
    size = min(skip, byte_size(bytes))
    s = %{s | skip: skip - size}
    if size == byte_size(bytes), do: s, else: bytes |> cut(size) |> elem(1) |> bytes(g, s)
  end

  defp bytes(new, g, s) do
    case s.pending do
      {:bytes, bytes} -> %{s | pending: {:bytes, bytes <> new}}
      _ -> %{flush(g, s) | pending: {:bytes, new}}
    end
  end

  # Characters over U+FFFF come as two units, one after the other.
  defp unit(unit, g, s) do
    s = %{s | skip: g.fallback}

    case s.pending do
      {:units, units} -> %{s | pending: {:units, <<units::binary, unit::16>>}}
      _ -> %{flush(g, s) | pending: {:units, <<unit::16>>}}
    end
  end

  # To be called before anything that changes `g`, or that ends a piece of text.
  defp flush(_g, %{pending: {:bytes, ""}} = s), do: s

  defp flush(g, s) do
    font = g.font || s.default_font

    text =
      case s.pending do
        {:bytes, bytes} when is_map_key(s.symbols, font) -> symbols(bytes)
        {:units, units} -> Charset.unicode(units, {:utf16, :big})
        {:bytes, bytes} -> Charset.decode(bytes, s.fonts[font] || s.charset)
      end

    put(text, g, %{s | pending: {:bytes, ""}})
  end

  defp symbols(bytes), do: for(<<c <- bytes>>, into: "", do: Font.symbol(c) || <<c::utf8>>)

  defp put(text, %{dest: :body} = g, s), do: run(text, g, s)
  defp put(text, %{dest: :label}, s), do: %{s | label: s.label <> text}
  defp put(text, %{dest: :field}, s), do: %{s | field: s.field <> text}

  defp put(text, %{dest: {:info, key}}, s) when key in ~w(title author),
    do: %{s | info: Map.update(s.info, key, text, &(&1 <> text))}

  defp put("Symbol" <> _, %{dest: :fonts}, s), do: put_in(s.symbols[s.font], true)

  defp put(text, %{dest: :styles} = g, s) do
    {name, _} = Map.get(s.styles, g.paragraph.style, {"", nil})
    %{s | styles: Map.put(s.styles, g.paragraph.style, {name <> text, g.paragraph.outline})}
  end

  defp put(_text, _g, s), do: s

  defp run(_content, %{text: %{hidden: true}}, s), do: s
  defp run(content, g, s), do: update_in(s.doc.runs, &[{g.href, g.text, content} | &1])

  ## Control words

  defp word(name, _, g, s) when name in @skip, do: {%{g | dest: :skip}, flush(g, s)}
  defp word("uc", n, g, s), do: {%{g | fallback: max(n || 1, 0)}, s}

  # Numbers over 32767 are written as negative ones. Symbol fonts have their
  # characters at U+F000 and on.
  defp word("u", n, g, s) when is_integer(n) do
    unit = Integer.mod(n, 65_536)
    {g, unit(if(unit in 0xF020..0xF0FF, do: sign(unit, g, s), else: unit), g, s)}
  end

  # The same text twice: for old programs, and then in Unicode in a group of its own.
  defp word("ud", _, %{dest: {:upr, dest}} = g, s), do: {%{g | dest: dest}, flush(g, s)}
  defp word(_, _, %{dest: {:upr, _}} = g, s), do: {g, flush(g, s)}
  defp word("upr", _, g, s), do: {%{g | dest: {:upr, g.dest}}, flush(g, s)}

  defp word(name, _, %{dest: {:info, _}} = g, s) when is_map_key(@symbols, name),
    do: {g, put(@symbols[name], g, flush(g, s))}

  defp word(name, n, g, s) do
    s = flush(g, s)

    case g.dest do
      :body ->
        body(name, n, g, s)

      dest when dest in [:fonts, :lists, :overrides, :old_list] ->
        {g, table(dest, name, n, s)}

      :info ->
        {info_group(name, g), s}

      {:info, key} when key in ~w(creatim revtim) and is_integer(n) ->
        {g, put_in(s, [:info, Access.key(key, %{}), name], n)}

      :styles ->
        {paragraph(name, n, g), s}

      _ ->
        {g, s}
    end
  end

  defp sign(unit, g, s) do
    with true <- is_map_key(s.symbols, g.font || s.default_font),
         <<sign::utf8>> <- Font.symbol(unit) do
      sign
    else
      _ -> unit - 0xF000
    end
  end

  defp info_group(name, g) when name in ~w(title author creatim revtim),
    do: %{g | dest: {:info, name}}

  # Subject, keywords and the like.
  defp info_group(_, g), do: %{g | dest: :skip}

  defp table(:fonts, name, n, s), do: font(name, n, s)
  defp table(:lists, name, n, s), do: list(name, n, s)
  defp table(:overrides, name, n, s), do: override(name, n, s)
  defp table(:old_list, name, _, s), do: old_list(name, s)

  defp font("f", n, s), do: %{s | font: n}
  defp font("fcharset", n, s), do: font_codepage(@charsets[n], s)
  defp font("cpg", n, s), do: font_codepage(n, s)
  defp font(_, _, s), do: s

  defp font_codepage(codepage, s) do
    case Charset.name(codepage) do
      nil -> s
      name -> %{s | fonts: Map.put(s.fonts, s.font, name)}
    end
  end

  # The levels of a list come before its number.
  defp list("list", _, s), do: %{s | levels: []}
  defp list("listlevel", _, s), do: %{s | levels: [nil | s.levels]}

  defp list(name, n, %{levels: [_ | levels]} = s) when name in ~w(levelnfc levelnfcn),
    do: %{s | levels: [n | levels]}

  # 23 is a bullet, and 255 no number.
  defp list("listid", n, s) do
    ordered =
      for {format, level} <- s.levels |> Enum.reverse() |> Enum.with_index(),
          format not in [nil, 23, 255],
          do: level

    %{s | lists: Map.put(s.lists, n, ordered)}
  end

  defp list(_, _, s), do: s

  defp override("listid", n, s), do: %{s | list: n}
  defp override("ls", n, s), do: %{s | overrides: Map.put(s.overrides, n, s.list)}
  defp override(_, _, s), do: s

  # Lists as Word 95 wrote them.
  defp old_list("pnlvlblt", s), do: %{s | old_list: :bullets}
  defp old_list("pnlvlbody", s), do: %{s | old_list: :numbers}
  defp old_list(_, s), do: s

  defp body("ansicpg", n, g, s), do: {g, %{s | charset: Charset.name(n || 0) || s.charset}}
  defp body("mac", _, g, s), do: {g, %{s | charset: "macintosh"}}
  defp body("pc", _, g, s), do: {g, %{s | charset: "ibm437"}}
  defp body("pca", _, g, s), do: {g, %{s | charset: "ibm850"}}
  defp body("deff", n, g, s), do: {g, %{s | default_font: n}}

  defp body("fonttbl", _, g, s), do: {%{g | dest: :fonts}, s}
  defp body("stylesheet", _, g, s), do: {%{g | dest: :styles}, s}
  defp body("listtable", _, g, s), do: {%{g | dest: :lists}, s}
  defp body("listoverridetable", _, g, s), do: {%{g | dest: :overrides}, s}
  defp body("info", _, g, s), do: {%{g | dest: :info}, s}
  defp body("pn", _, g, s), do: {%{g | dest: :old_list}, s}
  defp body("pntext", _, g, s), do: {%{g | dest: :label}, %{s | label: ""}}

  defp body("fldinst", _, g, s), do: {%{g | dest: :field}, %{s | field: ""}}

  defp body("fldrslt", _, g, s) do
    case Regex.run(~r/\A\s*HYPERLINK\s+(?:"([^"]+)"|([^\s"\\]\S*))/i, s.field) do
      nil -> {g, s}
      match -> {%{g | href: List.last(match) <> anchor(s.field)}, s}
    end
  end

  defp body("footnote", _, g, s) do
    n = s.count + 1
    s = run({:raw, "[^#{n}]"}, %{g | text: @plain}, %{s | count: n})
    open({:note, n}, g, s)
  end

  defp body("shptxt", _, g, s), do: open(:box, g, s)

  defp body("plain", _, g, s), do: {%{g | text: @plain, font: nil}, s}
  defp body("f", n, g, s), do: {%{g | font: n}, s}
  defp body("b", n, g, s), do: {put_in(g.text.bold, n != 0), s}
  defp body("i", n, g, s), do: {put_in(g.text.italic, n != 0), s}
  defp body("strike", n, g, s), do: {put_in(g.text.strike, n != 0), s}
  defp body("striked", n, g, s), do: {put_in(g.text.strike, n != 0), s}
  defp body("super", n, g, s), do: {put_in(g.text.raised, n != 0), s}
  defp body("nosupersub", _, g, s), do: {put_in(g.text.raised, false), s}
  # Text that tracked changes deleted is not in the document either.
  defp body(name, n, g, s) when name in ~w(v deleted), do: {put_in(g.text.hidden, n != 0), s}

  defp body("line", _, g, s), do: {g, run({"br", [], []}, g, s)}
  defp body(name, _, g, s) when is_map_key(@symbols, name), do: {g, run(@symbols[name], g, s)}
  defp body(name, _, g, s) when name in ~w(par sect page), do: {g, end_paragraph(g, s)}

  # ponytail: a table in a cell gives the text of its cells, in order. Markdown has
  # no way to write one.
  defp body("nestcell", _, g, s), do: {g, end_paragraph(put_in(g.paragraph.table?, true), s)}

  defp body("cell", _, g, s), do: end_cell(g, s)

  # The edges of the cells stay until the next \trowd, also for rows without one.
  defp body("trowd", _, g, s), do: {g, %{s | edges: [], left: 0, merged?: false}}
  defp body("trleft", n, g, s), do: {g, %{s | left: n || 0}}
  defp body("clmrg", _, g, s), do: {g, %{s | merged?: true}}

  # Word has 63 columns. All of them are looked at for each row.
  defp body("cellx", _, g, %{edges: edges} = s) when length(edges) > 200, do: {g, s}

  defp body("cellx", n, g, s),
    do: {g, %{s | edges: [{n || 0, s.merged?} | s.edges], merged?: false}}

  defp body("row", _, g, s), do: {g, end_row(s)}

  defp body("pard", n, g, s), do: {paragraph("pard", n, g), %{s | old_list: nil}}
  defp body(name, n, g, s), do: {paragraph(name, n, g), s}

  # The place in the page is apart from its address.
  defp anchor(field) do
    case Regex.run(~r/\s\\l\s+"([^"]+)"/i, field) do
      [_, anchor] -> "#" <> anchor
      nil -> ""
    end
  end

  defp paragraph("pard", _, g), do: %{g | paragraph: @paragraph}
  defp paragraph("s", n, g), do: put_in(g.paragraph.style, n)
  defp paragraph("outlinelevel", n, g), do: put_in(g.paragraph.outline, n)
  defp paragraph("ls", n, g), do: put_in(g.paragraph.list, n)
  defp paragraph("ilvl", n, g), do: put_in(g.paragraph.level, min(max(n || 0, 0), 8))
  defp paragraph("intbl", n, g), do: put_in(g.paragraph.table?, n != 0)
  defp paragraph(_, _, g), do: g

  ## Paragraphs, tables and what has text of its own

  defp open(closes, g, s) do
    outer = {s.doc, s.old_list, s.label, g.paragraph.table?}
    g = %{g | closes: closes, text: @plain, paragraph: @paragraph, href: nil}
    {g, %{s | doc: @empty, old_list: nil, label: "", outer: [outer | s.outer]}}
  end

  defp close(%{closes: closes} = g, %{outer: [outer | rest]} = s) when closes != nil do
    %{doc: %{blocks: blocks}} = s = finish(g, s)
    {doc, old_list, label, table?} = outer
    s = %{s | doc: doc, old_list: old_list, label: label, outer: rest}

    case closes do
      {:note, n} ->
        %{s | notes: [{n, blocks} | s.notes]}

      # Before the paragraph that the box hangs on.
      :box when table? or doc.cells != [] or doc.cell != [] ->
        update_in(s.doc.cell, &(blocks ++ &1))

      :box ->
        doc = end_table(doc)
        %{s | doc: %{doc | blocks: blocks ++ doc.blocks}}
    end
  end

  defp close(_g, s), do: s

  # The end of the document, or of a note or a box. A file that was cut can end in a row.
  defp finish(g, %{doc: doc} = s) do
    row? = doc.cell != [] or doc.cells != []
    s = end_paragraph(%{g | paragraph: %{@paragraph | table?: row?}}, s)
    s = if s.doc.cell == [], do: s, else: g |> end_cell(s) |> elem(1)
    s = if row?, do: end_row(s), else: s
    %{s | doc: end_table(s.doc)}
  end

  defp end_paragraph(g, %{doc: doc} = s) do
    heading = heading(g.paragraph, s)
    content = doc.runs |> Enum.reverse() |> content(heading)
    empty? = Enum.all?(doc.runs, fn {_, _, run} -> is_binary(run) and String.trim(run) == "" end)
    %{list: list, level: level} = g.paragraph
    doc = %{doc | runs: []}
    s = if empty?, do: s, else: count_old(g, s)

    block =
      cond do
        empty? -> []
        heading != nil -> [{"h#{heading}", [], content}]
        list not in [nil, 0] -> [{:item, level, list, ordered?(s, list, level), content}]
        s.old_list != nil -> [{:item, 0, {:old, s.old_count}, ordered?(s, nil, 0), content}]
        true -> [{"p", [], content}]
      end

    doc =
      if g.paragraph.table?,
        do: %{doc | cell: block ++ doc.cell},
        # An empty line parts two tables.
        else: doc |> end_table() |> Map.update!(:blocks, &(block ++ &1))

    %{s | doc: doc, label: ""}
  end

  # Old lists have no names. One that comes after something else and has "1." before its
  # first item is new, and with "3." it goes on.
  defp count_old(_g, %{old_list: nil} = s), do: s

  defp count_old(g, %{doc: doc} = s) do
    before = if g.paragraph.table?, do: doc.cell, else: doc.blocks
    goes_on? = match?([{:item, _, {:old, _}, _, _} | _], before)

    if goes_on? or s.label =~ ~r/\A\W*[^1ai\W]/iu or s.label =~ ~r/\w{2}/u,
      do: s,
      else: %{s | old_count: s.old_count + 1}
  end

  # Files for old and new programs say it twice, and some only the old way.
  defp ordered?(%{old_list: old}, _, _) when old != nil, do: old == :numbers
  defp ordered?(s, list, level), do: level in Map.get(s.lists, s.overrides[list], [])

  defp heading(%{outline: outline}, _) when outline in 0..5, do: outline + 1

  defp heading(%{style: style}, s) do
    {name, outline} = Map.get(s.styles, style, {"", nil})

    # "heading 1,Chapter;" has another name after the comma.
    case name |> String.split([",", ";"]) |> hd() |> String.trim() |> String.downcase() do
      "title" -> 1
      "heading " <> n when n in ~w(1 2 3 4 5 6) -> String.to_integer(n)
      _ -> if outline in 0..5, do: outline + 1
    end
  end

  # Neighbours with the same format are one text, and links go around all of theirs.
  defp content(runs, heading) do
    runs
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.flat_map(fn [{href, _, _} | _] = runs ->
      nodes =
        runs
        |> Enum.chunk_by(&elem(&1, 1))
        |> Enum.flat_map(fn [{_, format, _} | _] = runs ->
          format(Enum.map(runs, &elem(&1, 2)), format, heading)
        end)
        |> Html.merge()

      if href, do: [{"a", [{"href", href}], nodes}], else: nodes
    end)
  end

  # Headings are bold by themselves.
  defp format(nodes, format, heading) do
    nodes = if format.raised, do: [{"sup", [], nodes}], else: nodes
    nodes = if format.bold and heading == nil, do: [{"strong", [], nodes}], else: nodes
    nodes = if format.italic, do: [{"em", [], nodes}], else: nodes
    if format.strike, do: [{"s", [], nodes}], else: nodes
  end

  defp end_cell(g, s) do
    %{doc: doc} = s = end_paragraph(put_in(g.paragraph.table?, true), s)
    cell = doc.cell |> Enum.reverse() |> Docx.lists()
    {g, %{s | doc: %{doc | cell: [], cells: [cell | doc.cells]}}}
  end

  defp end_row(%{doc: doc} = s) do
    cells = Enum.reverse(doc.cells)
    edges = Enum.reverse(s.edges)
    # Without an edge for each cell, they are taken one after the other.
    row = if length(edges) == length(cells), do: merge(cells, edges, s.left), else: cells
    %{s | doc: %{doc | cells: [], rows: [row | doc.rows]}}
  end

  # As {left, right, cell}. A cell that is merged to the one before makes it wider.
  defp merge(cells, edges, left) do
    cells
    |> Enum.zip(edges)
    |> Enum.reduce([], fn
      {more, {right, true}}, [{left, _, cell} | row] -> [{left, right, cell ++ more} | row]
      {cell, {right, _}}, [] -> [{left, right, cell}]
      {cell, {right, _}}, [{_, left, _} | _] = row -> [{left, right, cell} | row]
    end)
    |> Enum.reverse()
  end

  defp end_table(%{rows: []} = doc), do: doc

  defp end_table(%{rows: rows} = doc) do
    rows = Enum.reverse(rows)
    regular? = rows |> Enum.uniq_by(&length/1) |> length() == 1
    placed? = Enum.all?(rows, fn row -> Enum.all?(row, &is_tuple/1) end)
    columns = if placed? and not regular?, do: columns(rows)
    rows = for row <- rows, do: {"tr", [], row(row, columns)}
    %{doc | rows: [], blocks: [{"table", [], rows} | doc.blocks]}
  end

  defp row(row, nil), do: Enum.map(row, &td(if(is_tuple(&1), do: elem(&1, 2), else: &1), 1))

  defp row([{first, _, _} | _] = row, columns) do
    before = if columns[first] > 0, do: [td([], columns[first])], else: []
    before ++ for {left, right, cell} <- row, do: td(cell, max(columns[right] - columns[left], 1))
  end

  defp row([], _columns), do: []

  defp td(cell, span), do: {"td", [{"colspan", "#{span}"}], cell}

  # The number of the column that each edge is at, over all rows. Edges closer than
  # this, 2 mm in twips, are the same: rows are often a little out of line.
  @snap 115

  defp columns(rows) do
    edges = for row <- rows, {left, right, _} <- row, edge <- [left, right], do: edge

    {columns, _} =
      edges
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map_reduce({nil, -1}, fn
        edge, {start, n} when start != nil and edge - start <= @snap -> {{edge, n}, {start, n}}
        edge, {_, n} -> {{edge, n + 1}, {edge, n + 1}}
      end)

    Map.new(columns)
  end
end
