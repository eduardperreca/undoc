defmodule Undoc.Xls do
  @moduledoc false
  # Excel 5 to 2003: a list of records, first those of the workbook and then
  # those of each sheet.

  alias Undoc.{Charset, Ole, Table, Xlsx}

  # The versions of the format, by the number in the first record.
  @biff5 0x0500
  @biff8 0x0600

  @bof 0x0809
  @eof 0x000A
  @continue 0x003C

  @errors %{
    0x00 => "#NULL!",
    0x07 => "#DIV/0!",
    0x0F => "#VALUE!",
    0x17 => "#REF!",
    0x1D => "#NAME?",
    0x24 => "#NUM!",
    0x2A => "#N/A"
  }

  def convert(binary, opts) do
    ole = Ole.open(binary)
    book = Ole.read(ole, "Workbook") || Ole.read(ole, "Book") || malformed()
    [{@bof, <<version::little-16, _::binary>>} | _] = records = records(book)
    if version not in [@biff5, @biff8], do: raise(Undoc.Error, reason: :unsupported_format)

    context =
      Enum.reduce(
        with_continued(records),
        %{
          version: version,
          charset: opts[:charset] || "windows1252",
          strings: %{},
          formats: %{},
          styles: [],
          epoch: Xlsx.epoch("0"),
          sheets: []
        },
        &global/2
      )

    styles = context.styles |> Enum.reverse() |> Enum.with_index()
    dates = for {id, i} <- styles, into: %{}, do: {i, Xlsx.date_kind(id, context.formats[id])}
    context = Map.put(context, :dates, dates)

    # Two names for one sheet are not something Excel writes.
    context.sheets
    |> Enum.reverse()
    |> Enum.uniq_by(&elem(&1, 1))
    |> Enum.map_join("\n\n", fn {name, offset} ->
      Table.sheet(name, book |> from(offset) |> records() |> rows(context), opts[:budget])
    end)
  end

  defp malformed, do: raise(Undoc.Error, reason: {:malformed, :xls})

  defp from(binary, at), do: binary_slice(binary, at..-1//1)

  # The records up to the end of the workbook or the sheet. Charts in a sheet have
  # records of their own inside, which are left out.
  defp records(binary), do: records(binary, 0, [])

  defp records(
         <<@bof::little-16, size::little-16, data::binary-size(size), rest::binary>>,
         0,
         []
       ),
       do: records(rest, 1, [{@bof, data}])

  defp records(
         <<@bof::little-16, size::little-16, _::binary-size(size), rest::binary>>,
         depth,
         acc
       ),
       do: records(rest, depth + 1, acc)

  defp records(<<@eof::little-16, _::binary>>, depth, acc) when depth <= 1, do: Enum.reverse(acc)

  defp records(
         <<@eof::little-16, size::little-16, _::binary-size(size), rest::binary>>,
         depth,
         acc
       ),
       do: records(rest, depth - 1, acc)

  defp records(<<id::little-16, size::little-16, data::binary-size(size), rest::binary>>, 1, acc),
    do: records(rest, 1, [{id, data} | acc])

  defp records(<<_::16, size::little-16, _::binary-size(size), rest::binary>>, depth, acc)
       when depth > 1,
       do: records(rest, depth, acc)

  defp records(_cut_short, _depth, acc), do: Enum.reverse(acc)

  # {id, [data, more data]}: a record holds 8 KB, and goes on in others.
  defp with_continued([{id, data} | rest]) do
    {more, rest} = Enum.split_while(rest, &match?({@continue, _}, &1))
    [{id, [data | Enum.map(more, &elem(&1, 1))]} | with_continued(rest)]
  end

  defp with_continued([]), do: []

  # Records of the workbook

  defp global({0x002F, _}, _context), do: raise(Undoc.Error, reason: :encrypted)

  defp global({0x0042, [<<codepage::little-16, _::binary>> | _]}, context),
    do: %{context | charset: Charset.name(codepage) || context.charset}

  defp global({0x0022, [<<1, 0, _::binary>> | _]}, context),
    do: %{context | epoch: Xlsx.epoch("1")}

  defp global({0x041E, [<<id::little-16, name::binary>> | more]}, context) do
    size = if context.version == @biff8, do: 16, else: 8
    <<length::little-size(^size), name::binary>> = name
    put_in(context.formats[id], text([name | more], length, context))
  end

  defp global({0x00E0, [<<_font::16, format::little-16, _::binary>> | _]}, context),
    do: %{context | styles: [format | context.styles]}

  # Only worksheets, which are of type 0. The rest are charts and macros.
  defp global({0x0085, [<<at::little-32, _hidden, 0, length, name::binary>> | _]}, context),
    do: %{context | sheets: [{text([name], length, context), at} | context.sheets]}

  defp global({0x00FC, [<<_total::32, count::little-32, data::binary>> | more]}, context),
    do: %{context | strings: shared([data | more], count, 0, %{})}

  defp global(_record, context), do: context

  # A string alone in a record. Excel 97 writes one byte for each character if it
  # can, and says so in a byte before them. Excel 5 uses the code page.
  defp text(chunks, length, %{version: @biff8}) do
    case take(chunks, 1) do
      {<<flags>>, chunks} -> chunks |> characters(length, flags, []) |> elem(0)
      _ -> ""
    end
  end

  defp text(chunks, length, context) do
    {bytes, _} = take(chunks, length)
    Charset.decode(bytes, context.charset)
  end

  # The strings of all the cells: %{0 => "a", 1 => "b"}. Data cut short gives
  # those that are there, however many the record says.
  defp shared(_chunks, 0, _index, acc), do: acc

  defp shared(chunks, count, index, acc) do
    with {<<length::little-16, flags>>, chunks} <- take(chunks, 3),
         {<<runs::little-16>>, chunks} <- take_if(chunks, flags, 8, 2),
         {<<extra::little-32>>, chunks} <- take_if(chunks, flags, 4, 4) do
      {text, chunks} = characters(chunks, length, flags, [])
      # Fonts and reading aids.
      {_, chunks} = take(chunks, runs * 4 + extra)
      shared(chunks, count - 1, index + 1, Map.put(acc, index, text))
    else
      _ -> acc
    end
  end

  defp take_if(chunks, flags, bit, size) do
    if Bitwise.band(flags, bit) == bit,
      do: take(chunks, size),
      else: {<<0::size(size * 8)>>, chunks}
  end

  # The next bytes, over as many records as it takes, or fewer at the end.
  defp take([chunk | rest], size) when byte_size(chunk) >= size,
    do: {binary_part(chunk, 0, size), [from(chunk, size) | rest]}

  defp take([chunk | rest], size) do
    {more, rest} = take(rest, size - byte_size(chunk))
    {chunk <> more, rest}
  end

  defp take([], _size), do: {"", []}

  # A record that goes on in the middle of a string says again how wide it is.
  defp characters(chunks, 0, _flags, acc), do: {joined(acc), chunks}
  defp characters([], _length, _flags, acc), do: {joined(acc), []}

  defp characters(["", <<flags, chunk::binary>> | rest], length, _flags, acc),
    do: characters([chunk | rest], length, flags, acc)

  defp characters([chunk | rest], length, flags, acc) do
    width = Bitwise.band(flags, 1) + 1
    count = min(length, div(byte_size(chunk), width))
    bytes = binary_part(chunk, 0, count * width)

    if count == 0 do
      {joined(acc), rest}
    else
      text = Charset.decode(bytes, if(width == 2, do: "utf16le", else: "windows1252"))
      characters([from(chunk, count * width) | rest], length - count, flags, [acc, text])
    end
  end

  defp joined(acc), do: IO.iodata_to_binary(acc)

  # Records of a sheet

  defp rows(records, context) do
    cells =
      records
      |> with_continued()
      |> Enum.reduce({%{}, nil}, fn record, {cells, formula} ->
        case cell(record, formula, context) do
          {:formula, at} -> {cells, at}
          found -> {Enum.reduce(found, cells, &put_cell/2), nil}
        end
      end)
      |> elem(0)

    cells |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))
  end

  defp put_cell({row, column, text}, cells) do
    case String.trim(text) do
      "" -> cells
      text -> Map.update(cells, row, %{column => text}, &Map.put(&1, column, text))
    end
  end

  # [{row, column, text}]. A formula that gives a string has it in the next record.
  defp cell(
         {0x00FD, [<<row::little-16, column::little-16, _::16, i::little-32, _::binary>> | _]},
         _,
         context
       ),
       do: [{row, column, Map.get(context.strings, i, "")}]

  defp cell(
         {id,
          [<<row::little-16, column::little-16, _::16, length::little-16, data::binary>> | more]},
         _,
         context
       )
       when id in [0x0204, 0x00D6],
       do: [{row, column, text([data | more], length, context)}]

  defp cell(
         {0x0203,
          [
            <<row::little-16, column::little-16, style::little-16, value::binary-8, _::binary>>
            | _
          ]},
         _,
         context
       ),
       do: [{row, column, value |> float() |> number(style, context)}]

  defp cell(
         {0x027E,
          [
            <<row::little-16, column::little-16, style::little-16, value::binary-4, _::binary>>
            | _
          ]},
         _,
         context
       ),
       do: [{row, column, value |> packed() |> number(style, context)}]

  # Numbers side by side. The last two bytes are the last column.
  defp cell({0x00BD, [<<row::little-16, first::little-16, cells::binary>> | _]}, _, context) do
    cells = for <<style::little-16, value::binary-4 <- cells>>, do: {style, value}

    for {{style, value}, column} <- Enum.with_index(cells, first),
        do: {row, column, value |> packed() |> number(style, context)}
  end

  defp cell(
         {0x0205, [<<row::little-16, column::little-16, _::16, value, error?, _::binary>> | _]},
         _,
         _context
       ),
       do: [{row, column, if(error? == 1, do: error(value), else: boolean(value))}]

  defp cell(
         {0x0006,
          [
            <<row::little-16, column::little-16, style::little-16, value::binary-8, _::binary>>
            | _
          ]},
         _,
         context
       ) do
    case value do
      <<0, _::binary-5, 0xFFFF::16>> -> {:formula, {row, column}}
      <<1, _, value, _::binary-3, 0xFFFF::16>> -> [{row, column, boolean(value)}]
      <<2, _, value, _::binary-3, 0xFFFF::16>> -> [{row, column, error(value)}]
      <<_::binary-6, 0xFFFF::16>> -> []
      _ -> [{row, column, value |> float() |> number(style, context)}]
    end
  end

  defp cell({0x0207, [<<length::little-16, data::binary>> | more]}, {row, column}, context),
    do: [{row, column, text([data | more], length, context)}]

  # Between a formula and its string there can be the formula it shares.
  defp cell({id, _}, {_, _} = at, _context) when id in [0x04BC, 0x0221, 0x0236],
    do: {:formula, at}

  defp cell(_record, _formula, _context), do: []

  defp boolean(0), do: "FALSE"
  defp boolean(_), do: "TRUE"
  defp error(code), do: Map.get(@errors, code, "#N/A")

  # nil for what is not a number.
  defp float(<<value::little-float-64>>), do: value
  defp float(_), do: nil

  # Thirty bits, of a whole number or of the start of a float, and maybe a hundredth.
  defp packed(<<bits::little-32>>) do
    <<high::30, whole::1, hundredth::1>> = <<bits::32>>

    value =
      if whole == 1 do
        <<n::signed-30>> = <<high::30>>
        n
      else
        float(<<0::32, high * 4::little-32>>)
      end

    if hundredth == 1 and value != nil, do: value / 100, else: value
  end

  defp number(nil, _style, _context), do: ""

  defp number(value, style, context) do
    kind = context.dates[style]

    cond do
      text = kind && Xlsx.date(value, kind, context.epoch) -> text
      is_float(value) and abs(value) < 1.0e15 and trunc(value) == value -> "#{trunc(value)}"
      true -> "#{value}"
    end
  end
end
