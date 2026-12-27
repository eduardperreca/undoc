defmodule Undoc.Xlsx do
  @moduledoc false

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, text_of: 1]
  alias Undoc.{Package, Table, Zip}

  @workbook "xl/workbook.xml"
  # Built-in number formats that show a date or a time.
  @date_formats Enum.concat([14..22, 27..36, 45..47, 50..58])

  def convert(binary, opts) do
    zip = Zip.open(binary, opts[:max_size])
    workbook = Package.xml(zip, @workbook)
    rels = Package.rels(zip, @workbook)

    context = %{
      strings: strings(Package.xml(zip, "xl/sharedStrings.xml")),
      dates: date_styles(Package.xml(zip, "xl/styles.xml")),
      epoch: epoch(workbook |> child("workbookPr") |> attr("date1904"))
    }

    for sheet <- workbook |> child("sheets") |> children("sheet"),
        {"worksheet", path} <- [rels[attr(sheet, "r:id")]] do
      rows = zip |> Package.xml(path) |> child("sheetData") |> children("row")
      "## #{attr(sheet, "name")}\n\n" <> (rows |> Enum.map(&row(&1, context)) |> table())
    end
    |> Enum.join("\n\n")
  end

  defp strings(xml) do
    xml |> children("si") |> Enum.with_index() |> Map.new(fn {si, i} -> {i, rich_text(si)} end)
  end

  # Text is in <t>, or in one <r><t> per format. <rPh> holds reading aids.
  defp rich_text(nil), do: ""

  defp rich_text({_, _, nodes}) do
    Enum.map_join(nodes, fn
      {"t", _, _} = t -> text_of(t)
      {"r", _, _} = r -> r |> child("t") |> text_of()
      _ -> ""
    end)
  end

  defp epoch(value) when value in ~w(1 true), do: ~N[1904-01-01 00:00:00]
  defp epoch(_), do: ~N[1899-12-30 00:00:00]

  # Indexes of the cell styles that show a number as a date.
  defp date_styles(xml) do
    custom =
      for format <- xml |> child("numFmts") |> children("numFmt"),
          code = Regex.replace(~r/"[^"]*"|\\.|\[[^\]]*\]/, attr(format, "formatCode") || "", ""),
          code =~ ~r/[ymdhs]/i,
          do: attr(format, "numFmtId")

    dates = MapSet.new(Enum.map(@date_formats, &Integer.to_string/1) ++ custom)

    for {xf, i} <- xml |> child("cellXfs") |> children("xf") |> Enum.with_index(),
        MapSet.member?(dates, attr(xf, "numFmtId")),
        into: MapSet.new(),
        do: Integer.to_string(i)
  end

  # A row as %{column => text}, without the empty cells.
  defp row(row, context) do
    row
    |> children("c")
    |> Enum.reduce({%{}, 1}, fn cell, {acc, next} ->
      column = column(attr(cell, "r")) || next
      text = cell |> value(context) |> String.trim()
      {if(text == "", do: acc, else: Map.put(acc, column, text)), column + 1}
    end)
    |> elem(0)
  end

  defp column(nil), do: nil

  defp column(ref) do
    for <<c <- ref>>, c in ?A..?Z, reduce: 0 do
      n -> n * 26 + c - ?A + 1
    end
  end

  defp value(cell, context) do
    text = cell |> child("v") |> text_of()

    case attr(cell, "t") do
      "s" -> Map.get(context.strings, String.to_integer(text), "")
      "inlineStr" -> cell |> child("is") |> rich_text()
      "b" -> if text == "1", do: "TRUE", else: "FALSE"
      type when type in [nil, "n"] -> number(text, attr(cell, "s"), context)
      _ -> text
    end
  end

  defp number(text, style, context) do
    with true <- MapSet.member?(context.dates, style),
         {serial, ""} <- Float.parse(text) do
      date(serial, context.epoch)
    else
      _ -> text
    end
  end

  defp date(serial, epoch) do
    # Excel believes 1900 was a leap year, so its first 59 days are one off.
    days = if serial < 60 and epoch.year == 1899, do: serial + 1, else: serial
    datetime = NaiveDateTime.add(epoch, round(days * 86_400))

    cond do
      serial < 1 -> datetime |> NaiveDateTime.to_time() |> Time.to_string()
      trunc(serial) == serial -> datetime |> NaiveDateTime.to_date() |> Date.to_string()
      true -> NaiveDateTime.to_string(datetime)
    end
  end

  # Rows and columns with nothing in them are dropped: a stray cell in the
  # corner of a sheet would otherwise give millions of empty ones.
  defp table(rows) do
    rows = Enum.reject(rows, &(&1 == %{}))
    columns = rows |> Enum.flat_map(&Map.keys/1) |> Enum.uniq() |> Enum.sort()
    rows |> Enum.map(fn row -> Enum.map(columns, &Map.get(row, &1, "")) end) |> Table.render()
  end
end
