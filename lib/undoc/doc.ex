defmodule Undoc.Doc do
  @moduledoc false
  # Word files from 97 to 2003. RTF says the same things in text, with the same names, so
  # the file is written as RTF, and `Undoc.Rtf` does the rest.
  #
  # The text is in pieces, in the order of `cp`, the number of the character. Formats
  # belong to places in the file instead, `fc`: pages of 512 bytes say which ones.

  import Bitwise

  alias Undoc.{Budget, Charset, Ole, Rtf}
  alias Undoc.Pdf.Font

  # What the header has after a fixed part: where each table starts, and its size.
  @tables 0x9A
  @styles 1
  @footnotes {2, 3}
  @endnotes {46, 47}
  @formats 12
  @paragraphs 13
  @fonts 15
  @fields 16
  @pieces 33
  @lists 73
  @list_numbers 74

  # Properties by their number. The others are not kept.
  @bold 0x0835
  @italic 0x0836
  @strike 0x0837
  @double_strike 0x2A53
  @hidden 0x083C
  @deleted 0x0800
  @raised 0x2A48
  @symbol 0x6A09
  @font 0x4A4F
  @style 0x4600
  @level 0x260A
  @list 0x460B
  @outline 0x2640
  @in_table 0x2416
  @row_end 0x2417
  @cells 0xD608
  # The properties are too many, and in another stream.
  @elsewhere [0x6645, 0x6646]
  @kept [
          @bold,
          @italic,
          @strike,
          @double_strike,
          @hidden,
          @deleted,
          @raised,
          @symbol,
          @font,
          @style,
          @level,
          @list,
          @outline,
          @in_table,
          @row_end,
          @cells
        ] ++ @elsewhere

  # What a byte over 127 is.
  @upper 0x80..0xFF
         |> Enum.map(&(<<&1>> |> Charset.decode("windows1252") |> String.to_charlist() |> hd()))
         |> List.to_tuple()

  def convert(binary, opts) do
    ole = Ole.open(binary)
    {word, table} = streams(ole)
    <<_::binary-0x4C, sizes::binary-32, _::binary>> = word

    [text, footnotes, headers, macros, comments, endnotes, boxes, _] =
      for <<n::little-32 <- sizes>>, do: n

    part = &part(word, table, &1)
    {pieces, extra} = pieces(part.(@pieces))
    styles = styles(part.(@styles))

    context = %{
      word: word,
      data: Ole.read(ole, "Data") || "",
      budget: opts[:budget],
      # A small file can say that all of its text comes a million times. In a real one
      # each part comes once.
      text: Budget.new(4 * byte_size(word)),
      pieces: List.to_tuple(pieces),
      extra: extra,
      formats: pages(word, part.(@formats), &format/2),
      paragraphs: pages(word, part.(@paragraphs), &paragraph/2),
      styles: Map.new(styles, fn {id, _} -> {id, inherit(id, styles, 10)} end),
      # The numbers of the fonts that have "μ" in the place of "m".
      signs: for({"Symbol" <> _, n} <- Enum.with_index(fonts(part.(@fonts))), do: n),
      links: MapSet.new(for {at, _, <<_::3, 0x13::5, 88>>} <- plex(part.(@fields), 2), do: at),
      notes: %{}
    }

    ends = text + footnotes + headers + macros + comments

    notes =
      Map.merge(
        notes(part, @footnotes, text, context),
        notes(part, @endnotes, ends, context)
      )

    # ponytail: text boxes come after the text. Where they belong is in the drawings: read
    # those if files need it.
    boxes = {ends + endnotes, ends + endnotes + boxes}

    [
      "{\\rtf1\\uc0 ",
      lists(part.(@lists), part.(@list_numbers), table, word),
      range({0, text}, %{context | notes: notes}),
      "\\pard\\par ",
      range(boxes, context),
      "}"
    ]
    |> IO.iodata_to_binary()
    |> Rtf.convert(opts)
  end

  defp streams(ole) do
    case Ole.read(ole, "WordDocument") do
      <<0xA5EC::little-16, version::little-16, _::48, flags::little-16, _::binary>> = word
      when version >= 193 ->
        if (flags &&& 0x100) != 0, do: raise(Undoc.Error, reason: :encrypted)
        {word, Ole.read(ole, if((flags &&& 0x200) != 0, do: "1Table", else: "0Table")) || ""}

      # Word 95 and before.
      _ ->
        raise Undoc.Error, reason: :unsupported_format
    end
  end

  defp part(word, table, index) do
    case slice(word, @tables + 8 * index, 8) do
      <<at::little-32, size::little-32>> -> slice(table, at, size)
      _ -> ""
    end
  end

  # As much as there is.
  defp slice(binary, at, _size) when at >= byte_size(binary), do: ""
  defp slice(binary, at, size), do: binary_part(binary, at, min(size, byte_size(binary) - at))

  # [{from, to, data}] from a list of positions, one more than the data, and the data.
  defp plex(binary, size) do
    count = max(div(byte_size(binary) - 4, size + 4), 0)
    positions = for <<position::little-32 <- slice(binary, 0, 4 * (count + 1))>>, do: position

    for {{from, to}, i} <- positions |> Enum.zip(Enum.drop(positions, 1)) |> Enum.with_index(),
        from < to,
        do: {from, to, slice(binary, 4 * (count + 1) + i * size, size)}
  end

  # The item of a sorted tuple that has the position, by its index.
  defp find(items, position), do: find(items, position, 0, tuple_size(items) - 1)
  defp find(_items, _position, low, high) when low > high, do: nil

  defp find(items, position, low, high) do
    middle = div(low + high, 2)
    item = elem(items, middle)

    cond do
      position < elem(item, 0) -> find(items, position, low, middle - 1)
      position >= elem(item, 1) -> find(items, position, middle + 1, high)
      true -> middle
    end
  end

  ## Properties

  # The pieces, and the properties that some of them add. They come before.
  defp pieces(binary, extra \\ [])

  defp pieces(<<1, size::little-16, props::binary-size(size), rest::binary>>, extra),
    do: pieces(rest, [props(props) | extra])

  defp pieces(<<2, size::little-32, plex::binary>>, extra) do
    pieces =
      for {from, to, <<_::16, at::little-32, more::little-16>>} <-
            plex |> slice(0, size) |> plex(8) do
        # One byte for each character, or two.
        {at, width} =
          if (at &&& 0x40000000) != 0,
            do: {div(at &&& 0x3FFFFFFF, 2), 1},
            else: {at &&& 0x3FFFFFFF, 2}

        {from, to, at, width, if((more &&& 1) != 0, do: more >>> 1)}
      end

    {Enum.sort(pieces), extra |> Enum.reverse() |> List.to_tuple()}
  end

  defp pieces(_, _extra), do: raise(Undoc.Error, reason: {:malformed, :doc})

  # [{from, to, properties}] of all the pages, in order. A page counts once, or a small
  # file could name one a million times.
  defp pages(word, plex, read) do
    numbers = for {_, _, <<n::little-32>>} <- plex(plex, 4), do: n &&& 0x3FFFFF

    for n <- Enum.uniq(numbers),
        <<positions::binary-511, count>> = page <- [slice(word, n * 512, 512)],
        item <- read.(page, {positions, count}) do
      item
    end
    |> Enum.sort()
    |> List.to_tuple()
  end

  defp format(page, {positions, count}) do
    for {{from, to}, i} <- between(positions, count) do
      <<at>> = slice(positions, 4 * (count + 1) + i, 1)
      {from, to, if(at == 0, do: %{}, else: page |> sized(at * 2) |> props())}
    end
  end

  defp paragraph(page, {positions, count}) do
    for {{from, to}, i} <- between(positions, count) do
      <<at>> = slice(positions, 4 * (count + 1) + 13 * i, 1)

      props =
        case slice(page, at * 2, 512) do
          _ when at == 0 -> ""
          <<0, size, rest::binary>> -> slice(rest, 0, size * 2)
          <<size, rest::binary>> -> slice(rest, 0, size * 2 - 1)
        end

      case props do
        <<style::little-16, props::binary>> ->
          {from, to, Map.put_new(props(props), @style, style)}

        _ ->
          {from, to, %{}}
      end
    end
  end

  # A damaged page can have more than fits.
  defp between(positions, count) do
    positions = for <<at::little-32 <- slice(positions, 0, 4 * (min(count, 101) + 1))>>, do: at
    positions |> Enum.zip(Enum.drop(positions, 1)) |> Enum.with_index()
  end

  defp sized(binary, at) do
    case slice(binary, at, 256) do
      <<size, rest::binary>> -> slice(rest, 0, size)
      _ -> ""
    end
  end

  # %{number => value}, the last one of each. The number says how long the value is.
  defp props(binary, acc \\ %{})

  defp props(<<@cells::little-16, size::little-16, rest::binary>>, acc) do
    size = max(size - 1, 0)
    rest |> slice(size, byte_size(rest)) |> props(Map.put(acc, @cells, slice(rest, 0, size)))
  end

  defp props(<<op::little-16, rest::binary>>, acc) do
    {size, rest} =
      case {op >>> 13, rest} do
        {6, <<size, rest::binary>>} -> {size, rest}
        {kind, rest} -> {elem({1, 1, 2, 4, 2, 2, 0, 3}, kind), rest}
      end

    case rest do
      <<value::little-unit(8)-size(^size), rest::binary>> ->
        props(rest, if(op in @kept, do: Map.put(acc, op, value), else: acc))

      _ ->
        acc
    end
  end

  defp props(_, acc), do: acc

  # The names, in the order of their numbers.
  defp fonts(<<_::32, fonts::binary>>) do
    for <<size, font::binary-size(size) <- fonts>>,
      do: font |> slice(39, 128) |> Charset.decode("utf16le")
  end

  defp fonts(_), do: []

  # %{number => {the one it is based on, properties}}
  defp styles(<<size::little-16, header::binary-size(size), rest::binary>>) do
    <<_::16, base::little-16, _::binary>> = header
    rest |> styles(base, 0, []) |> Map.new()
  end

  defp styles(_), do: %{}

  defp styles(<<size::little-16, style::binary-size(size), rest::binary>>, base, n, acc) do
    rest = if rem(size, 2) == 1, do: slice(rest, 1, byte_size(rest)), else: rest
    styles(rest, base, n + 1, [{n, style(style, base)} | acc])
  end

  defp styles(_, _base, _n, acc), do: acc

  # The number of a style that comes with Word is the same in every language: 1 to 9 are
  # the headings, and 62 is the title.
  defp style(<<id::little-16, kind::little-16, _::binary>> = style, base)
       when (kind &&& 15) == 1 do
    outline =
      case id &&& 0xFFF do
        62 -> 0
        n when n in 1..9 -> n - 1
        _ -> nil
      end

    props =
      with <<length::little-16, rest::binary>> <- slice(style, base, byte_size(style)),
           <<_::binary-size(^length), _::binary-size(^length), _::16, size::little-16,
             props::binary>> <- rest,
           <<_::16, props::binary>> <- slice(props, 0, size) do
        props(props)
      else
        _ -> %{}
      end

    {kind >>> 4, if(outline, do: Map.put_new(props, @outline, outline), else: props)}
  end

  defp style(_, _), do: {nil, %{}}

  defp inherit(id, styles, left) do
    case styles do
      %{^id => {base, props}} when left > 0 ->
        base |> inherit(styles, left - 1) |> Map.merge(props)

      _ ->
        %{}
    end
  end

  ## Lists

  # The levels of each list come after the table, all together.
  defp lists(lists, numbers, table, word) do
    <<at::little-32, size::little-32>> = slice(word, @tables + 8 * @lists, 8)
    levels = slice(table, at + size, byte_size(table))

    {lists, _} =
      for(<<id::little-32, _::binary-22, flags, _ <- counted(lists, 2, 28)>>, do: {id, flags})
      |> Enum.map_reduce(levels, fn {id, flags}, levels ->
        {formats, levels} = levels(levels, if((flags &&& 1) == 1, do: 1, else: 9), [])
        {["{\\list", formats, "\\listid#{id}}"], levels}
      end)

    ids = for <<id::little-32, _::binary-12 <- counted(numbers, 4, 16)>>, do: id
    numbers = for {id, n} <- Enum.with_index(ids, 1), do: "{\\listoverride\\listid#{id}\\ls#{n}}"
    ["{\\*\\listtable", lists, "}{\\*\\listoverridetable", numbers, "}"]
  end

  # The items of a table that starts with how many it has.
  defp counted(table, bytes, size) do
    case table do
      <<count::little-unit(8)-size(^bytes), items::binary>> -> slice(items, 0, count * size)
      _ -> ""
    end
  end

  defp levels(
         <<_::32, format, _::binary-19, chars, props, _::16, rest::binary>>,
         left,
         acc
       )
       when left > 0 do
    case rest do
      <<_::binary-size(^chars), _::binary-size(^props), size::little-16, _::binary-size(size),
        _::binary-size(size), rest::binary>> ->
        levels(rest, left - 1, ["\\listlevel\\levelnfc#{format} " | acc])

      _ ->
        {Enum.reverse(acc), ""}
    end
  end

  defp levels(rest, _left, acc), do: {Enum.reverse(acc), rest}

  ## Text

  # %{cp of the mark => the note as RTF}
  defp notes(part, {marks, texts}, start, context) do
    texts = for {from, to, _} <- texts |> part.() |> plex(0), do: {start + from, start + to}

    for {{at, _, _}, range} <- Enum.zip(plex(part.(marks), 2), texts), into: %{} do
      {at, ["{\\footnote ", range(range, context), "}"]}
    end
  end

  # The text between two positions, as RTF that closes what it opens.
  defp range({from, to}, context) do
    state = %{cp: from, format: nil, fields: [], codes: 0, out: []}
    state = pieces(find(context.pieces, from), to, context, state)
    links = for :link <- state.fields, do: "}}"
    [Enum.reverse(state.out) | links]
  end

  defp pieces(i, to, %{pieces: pieces} = context, state)
       when i < tuple_size(pieces) and state.cp < to do
    {from, till, at, width, extra} = elem(pieces, i)
    # In a damaged file they can overlap.
    skip = max(state.cp - from, 0)
    text = slice(context.word, at + skip * width, (min(till, to) - from - skip) * width)
    Budget.spend(context.text, :read, byte_size(text))
    Budget.spend(context.budget, :read, byte_size(text))

    extra =
      if extra && extra < tuple_size(context.extra), do: elem(context.extra, extra), else: %{}

    state = formats(text, at + skip * width, width, extra, context, state)
    pieces(i + 1, to, context, %{state | cp: max(till, state.cp)})
  end

  defp pieces(_i, _to, _context, state), do: state

  # Cuts the text where the format changes.
  defp formats("", _at, _width, _extra, _context, state), do: state

  defp formats(text, at, width, extra, %{formats: formats} = context, state) do
    {props, size} =
      case find(formats, at) do
        nil -> {%{}, byte_size(text)}
        i -> {elem(elem(formats, i), 2), elem(elem(formats, i), 1) - at}
      end

    size = size |> max(width) |> min(byte_size(text))
    <<now::binary-size(^size), rest::binary>> = text
    props = Map.merge(props, extra)

    run = %{
      extra: extra,
      width: width,
      format: rtf_format(props),
      hidden?: on?(props, @hidden) or on?(props, @deleted),
      symbol: props[@symbol],
      sign?: props[@font] in context.signs
    }

    formats(rest, at + size, width, extra, context, chars(now, at, run, context, state))
  end

  defp rtf_format(props) do
    [
      "\\plain",
      if(on?(props, @bold), do: "\\b", else: ""),
      if(on?(props, @italic), do: "\\i", else: ""),
      if(on?(props, @strike) or on?(props, @double_strike), do: "\\strike", else: ""),
      if(props[@raised] == 1, do: "\\super", else: ""),
      " "
    ]
    |> IO.iodata_to_binary()
  end

  # 128 is what the style says, and 129 the opposite.
  # ponytail: takes for granted that the style says no. Read the formats of styles if a
  # file has one that hides its text.
  defp on?(props, name), do: props[name] in [1, 129]

  defp chars(<<c, rest::binary>>, at, %{width: 1} = run, context, state) do
    c = if c < 0x80, do: c, else: elem(@upper, c - 0x80)
    chars(rest, at + 1, run, context, c |> char(at, run, context, state) |> note(context))
  end

  defp chars(<<c::little-16, rest::binary>>, at, %{width: 2} = run, context, state),
    do: chars(rest, at + 2, run, context, c |> char(at, run, context, state) |> note(context))

  defp chars(_, _at, _run, _context, state), do: state

  defp note(%{cp: cp} = state, %{notes: notes}) do
    state = %{state | cp: cp + 1}

    case notes do
      %{^cp => note} when state.codes == 0 -> %{state | out: [note | state.out]}
      _ -> state
    end
  end

  # A field is its code, then what it gives: 19 HYPERLINK "address" 20 words 21. Word has
  # the code in the language of its user, and a list that says what each field is.
  defp char(0x13, _, _, context, state) do
    code = if state.cp in context.links, do: "HYPERLINK ", else: ""
    %{state | fields: [code | state.fields], codes: state.codes + 1}
  end

  defp char(0x14, _, _, _, %{fields: [code | fields], codes: codes} = state)
       when is_binary(code) do
    with 1 <- codes,
         [address] <- Regex.run(~r/\A\s*HYPERLINK\s+(?:[^\s"]+\s+)?\K".*/is, code) do
      address = for <<c::utf8 <- address>>, do: escape(c)
      open = ["{\\field{\\*\\fldinst HYPERLINK ", address, "}{\\fldrslt "]
      %{state | fields: [:link | fields], codes: 0, out: [open | state.out]}
    else
      _ -> %{state | fields: [:other | fields], codes: codes - 1}
    end
  end

  defp char(0x15, _, _, _, %{fields: [field | fields]} = state) do
    state = %{state | fields: fields}

    case field do
      # The format is that of before the group.
      :link -> %{state | out: ["}}" | state.out], format: nil}
      :other -> state
      _code -> %{state | codes: state.codes - 1}
    end
  end

  defp char(c, at, run, context, state) when c in [0x07, 0x0C, 0x0D] do
    # A code ends in its paragraph. If it doesn't, the file is damaged.
    fields =
      if state.codes == 0,
        do: state.fields,
        else: Enum.map(state.fields, &if(&1 == :link, do: :link, else: :other))

    mark = at |> paragraph_props(run, context) |> mark(c)
    %{state | fields: fields, codes: 0, out: [mark | state.out]}
  end

  defp char(c, _, _, _, %{codes: codes} = state) when codes > 0 do
    case state.fields do
      [code | fields] when is_binary(code) and c >= 0x20 and c not in 0xD800..0xDFFF ->
        %{state | fields: [<<code::binary, c::utf8>> | fields]}

      _ ->
        state
    end
  end

  defp char(_, _, %{hidden?: true}, _, state), do: state
  defp char(0x09, _, run, _, state), do: put("\\tab ", run, state)
  defp char(0x0B, _, run, _, state), do: put("\\line ", run, state)
  defp char(0x1E, _, run, _, state), do: put("\\_", run, state)

  # A character of another font is in the properties, after the number of the font.
  defp char(0x28, _, %{symbol: symbol} = run, context, state) when symbol != nil,
    do: put(sign(symbol >>> 16, (symbol &&& 0xFFFF) in context.signs), run, state)

  # Marks of pictures and the like, and hyphens that only show at the end of a line.
  defp char(c, _, _, _, state) when c < 0x20, do: state
  defp char(c, _, run, _, state) when c in 0xF020..0xF0FF, do: put(sign(c, run.sign?), run, state)
  defp char(c, _, run, _, state), do: put(escape(c), run, state)

  defp sign(c, sign?) do
    with true <- sign?, <<sign::utf8>> <- Font.symbol(c), do: escape(sign), else: (_ -> escape(c))
  end

  defp put(text, %{format: format}, %{format: format} = state),
    do: %{state | out: [text | state.out]}

  defp put(text, %{format: format}, state),
    do: %{state | format: format, out: [text, format | state.out]}

  defp escape(c) when c in ~c"\\{}", do: <<?\\, c>>
  defp escape(c) when c < 0x80, do: <<c>>
  defp escape(c), do: "\\u#{c} "

  ## Paragraphs

  defp paragraph_props(at, run, %{paragraphs: paragraphs} = context) do
    own = if i = find(paragraphs, at), do: elem(elem(paragraphs, i), 2), else: %{}
    own = own |> elsewhere(context) |> Map.merge(run.extra)
    Map.merge(context.styles[own[@style] || 0] || %{}, own)
  end

  defp elsewhere(props, context) do
    with at when at != nil <- Enum.find_value(@elsewhere, &props[&1]),
         <<size::little-16, _::binary>> <- slice(context.data, at, 2) do
      # Many paragraphs can share one.
      Budget.spend(context.budget, :read, size)
      context.data |> slice(at + 2, size) |> props(props)
    else
      _ -> props
    end
  end

  defp mark(%{@row_end => 1} = props, 0x07), do: ["\\trowd", edges(props[@cells]), "\\row "]
  defp mark(props, 0x07), do: [paragraph_format(props), "\\cell "]
  defp mark(props, _), do: [paragraph_format(props), "\\par "]

  defp paragraph_format(props) do
    [
      "\\pard",
      if(props[@in_table] == 1, do: "\\intbl", else: ""),
      if(outline = props[@outline], do: "\\outlinelevel#{outline}", else: ""),
      # Over 2047 are texts that have been taken out of a list.
      if(props[@list] in 1..2046,
        do: "\\ls#{props[@list]}\\ilvl#{props[@level] || 0}",
        else: ""
      )
    ]
  end

  # The left edge, the right one of each cell, and then 20 bytes about each. A cell that
  # is merged to others says so in the first two bits.
  defp edges(<<count, rest::binary>>) when count <= 64 do
    case rest do
      <<left::little-signed-16, edges::binary-size(^count)-unit(16), cells::binary>> ->
        merged = for(<<_::6, merged::2, _::binary-19 <- cells>>, do: merged != 0) ++ [false]
        edges = for <<edge::little-signed-16 <- edges>>, do: edge

        {edges, _} =
          edges
          |> Enum.zip(Stream.concat(merged, Stream.cycle([false])))
          |> Enum.map_reduce(false, fn {edge, merged?}, before? ->
            {[if(merged? and before?, do: "\\clmrg", else: ""), "\\cellx#{edge}"], merged?}
          end)

        ["\\trleft#{left}" | edges]

      _ ->
        []
    end
  end

  defp edges(_), do: []
end
