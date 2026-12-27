defmodule Undoc.Table do
  @moduledoc false

  # A GFM table from rows of strings. The first row is the header, since GFM
  # can't express a table without one.
  def render([]), do: ""

  def render(rows) do
    width = rows |> Enum.map(&length/1) |> Enum.max()
    [header | body] = Enum.map(rows, &row(&1, width))
    rule = row(List.duplicate("---", width), width)
    Enum.join([header, rule | body], "\n")
  end

  defp row(cells, width) do
    cells = Enum.map(cells, &cell/1) ++ List.duplicate("", width - length(cells))
    "| " <> Enum.join(cells, " | ") <> " |"
  end

  defp cell(text) do
    text |> String.trim() |> String.replace(~r/\s*\n\s*/, " ") |> String.replace("|", "\\|")
  end
end
