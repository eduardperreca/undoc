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

  # A table from rows as %{column => text}. Rows and columns with nothing in them are dropped: a stray cell in the
  # corner of a sheet would otherwise give millions of empty ones.
  def sparse(rows) do
    rows = Enum.reject(rows, &(&1 == %{}))
    columns = rows |> Enum.flat_map(&Map.keys/1) |> Enum.uniq() |> Enum.sort()
    rows |> Enum.map(fn row -> Enum.map(columns, &Map.get(row, &1, "")) end) |> render()
  end

  defp row(cells, width) do
    cells = Enum.map(cells, &cell/1) ++ List.duplicate("", width - length(cells))
    "| " <> Enum.join(cells, " | ") <> " |"
  end

  defp cell(text) do
    text |> String.trim() |> String.replace(~r/\s*\n\s*/, " ") |> String.replace("|", "\\|")
  end
end
