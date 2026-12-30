defmodule Undoc.Xlsx do
  @moduledoc false

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, text_of: 1]
  alias Undoc.{Package, Table, Zip}

  # Built-in number formats that show a date or a time.
  @date_formats Enum.concat([14..22, 27..36, 45..47, 50..58])

  def convert(binary, opts) do
    zip = Zip.open(binary, opts[:budget])
    main = Package.main(zip, "xl/workbook.xml")
    workbook = Package.xml(zip, main)
    rels = Package.rels(zip, main)
    part = &Package.part(rels, &1, "xl/#{&1}.xml")

    context = %{
      strings: strings(Package.xml(zip, part.("sharedStrings"))),
      dates: date_styles(Package.xml(zip, part.("styles"))),
      epoch: epoch(workbook |> child("workbookPr") |> attr("date1904"))
    }

    for sheet <- workbook |> child("sheets") |> children("sheet"),
        {"worksheet", path} <- [rels[attr(sheet, "r:id")]] do
      # The rows are replaced by their cells while the sheet is read.
      data =
        zip |> Package.xml(path, each: {"row", &{:row, row(&1, context)}}) |> child("sheetData")

      rows = for {_, _, rows} <- List.wrap(data), {:row, cells} <- rows, do: cells
      Table.sheet(attr(sheet, "name"), rows, opts[:budget])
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

  def epoch(value) when value in ~w(1 true), do: ~N[1904-01-01 00:00:00]
  def epoch(_), do: ~N[1899-12-30 00:00:00]

  # The cell styles that show a number as a date or a time: %{index => kind}.
  defp date_styles(xml) do
    codes =
      for format <- xml |> child("numFmts") |> children("numFmt"),
          into: %{},
          do: {attr(format, "numFmtId"), attr(format, "formatCode")}

    for {xf, i} <- xml |> child("cellXfs") |> children("xf") |> Enum.with_index(),
        id = attr(xf, "numFmtId"),
        kind = date_kind(String.to_integer(id), codes[id]),
        into: %{},
        do: {Integer.to_string(i), kind}
  end

  # What a number format shows, from its id or its code: a :date, a :duration, whose
  # hours go on after 24, or nil.
  def date_kind(46, _code), do: :duration
  def date_kind(id, _code) when id in @date_formats, do: :date
  def date_kind(_id, nil), do: nil

  def date_kind(_id, code) do
    code = String.replace(code, ~r/"[^"]*"|\\./, "")

    cond do
      code =~ ~r/\[(h+|m+|s+)\]/i -> :duration
      String.replace(code, ~r/\[[^\]]*\]/, "") =~ ~r/[ymdhs]/i -> :date
      true -> nil
    end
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
      # Some programs leave the number out of empty cells.
      "s" when text != "" -> Map.get(context.strings, String.to_integer(text), "")
      "inlineStr" -> cell |> child("is") |> rich_text()
      "b" -> if text == "1", do: "TRUE", else: "FALSE"
      type when type in [nil, "n"] -> number(text, attr(cell, "s"), context)
      _ -> text
    end
  end

  defp number(text, style, context) do
    with kind when kind != nil <- context.dates[style],
         {serial, ""} <- Float.parse(text) do
      date(serial, kind, context.epoch) || text
    else
      _ -> text
    end
  end

  # The day after the last one that Excel has, the end of the year 9999.
  @end_of_dates 2_958_466

  def date(serial, :duration, _epoch) when abs(serial) < @end_of_dates do
    seconds = round(abs(serial) * 86_400)

    <<_hours::binary-2, minutes::binary>> =
      seconds |> rem(3600) |> Time.from_seconds_after_midnight() |> Time.to_string()

    "#{if serial < 0, do: "-"}#{div(seconds, 3600)}#{minutes}"
  end

  # nil for numbers that are not dates.
  def date(serial, _kind, _epoch) when serial < 0 or serial >= @end_of_dates, do: nil

  def date(serial, :date, epoch) do
    # Excel believes 1900 was a leap year, so its first 59 days are one off.
    days = if serial < 60 and epoch.year == 1899, do: serial + 1, else: serial
    datetime = NaiveDateTime.add(epoch, round(days * 86_400))

    cond do
      serial < 1 -> datetime |> NaiveDateTime.to_time() |> Time.to_string()
      trunc(serial) == serial -> datetime |> NaiveDateTime.to_date() |> Date.to_string()
      true -> NaiveDateTime.to_string(datetime)
    end
  end
end
