defmodule Undoc.Csv do
  @moduledoc false

  def convert(binary, opts) do
    text = Undoc.Text.decode(binary, opts)
    [first | _] = String.split(text, ["\n", "\r"], parts: 2)
    <<separator>> = Enum.max_by([",", ";", "\t"], &length(String.split(first, &1)))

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
