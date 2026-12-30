defmodule Undoc.Csv do
  @moduledoc false

  def convert(binary, opts) do
    text = Undoc.Text.decode(binary, opts)
    # Names in quotes can have any of the separators, and those of a TSV file, which
    # has no quotes, can too: nobody writes a tab in a name.
    start =
      text |> binary_part(0, min(byte_size(text), 65_536)) |> String.replace(~r/"[^"]*"?/, "")

    [first | _] = String.split(start, ["\n", "\r"], parts: 2)

    separator =
      if String.contains?(first, "\t"),
        do: ?\t,
        else: Enum.max_by(~c",;", &length(:binary.split(first, <<&1>>, [:global])))

    text |> field(separator, "", [], []) |> Undoc.Table.render()
  end

  # RFC 4180: fields may be quoted, and a quoted one may hold separators, line
  # breaks and doubled quotes.
  defp field("", _sep, "", [], rows), do: Enum.reverse(rows)
  defp field("", sep, acc, row, rows), do: field("", sep, "", [], end_row(acc, row, rows))
  defp field("\"" <> rest, sep, "", row, rows), do: quoted(rest, sep, "", row, rows)
  defp field("\r\n" <> rest, sep, acc, row, rows), do: field("\n" <> rest, sep, acc, row, rows)
  # Old Macs, and Excel when it writes for them.
  defp field("\r" <> rest, sep, acc, row, rows), do: field("\n" <> rest, sep, acc, row, rows)

  defp field("\n" <> rest, sep, acc, row, rows),
    do: field(rest, sep, "", [], end_row(acc, row, rows))

  defp field(<<sep, rest::binary>>, sep, acc, row, rows),
    do: field(rest, sep, "", [acc | row], rows)

  defp field(<<c, rest::binary>>, sep, acc, row, rows),
    do: field(rest, sep, <<acc::binary, c>>, row, rows)

  defp quoted("\"\"" <> rest, sep, acc, row, rows),
    do: quoted(rest, sep, acc <> "\"", row, rows)

  defp quoted("\"" <> rest, sep, acc, row, rows), do: field(rest, sep, acc, row, rows)
  defp quoted("", sep, acc, row, rows), do: field("", sep, acc, row, rows)

  defp quoted(<<c, rest::binary>>, sep, acc, row, rows),
    do: quoted(rest, sep, <<acc::binary, c>>, row, rows)

  defp end_row("", [], rows), do: rows
  defp end_row(acc, row, rows), do: [Enum.reverse([acc | row]) | rows]
end
