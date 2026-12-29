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

  # A table from rows as %{column => text}. Rows and columns with nothing in them
  # are dropped: a stray cell in the corner of a sheet would otherwise give
  # millions of empty ones.
  def sparse(rows) do
    rows = Enum.reject(rows, &(&1 == %{}))
    columns = rows |> Enum.reduce(%{}, &Map.merge(&2, &1)) |> Map.keys() |> Enum.sort()
    rows |> Enum.map(fn row -> Enum.map(columns, &Map.get(row, &1, "")) end) |> render()
  end

  defp row(cells, width) do
    cells = Enum.map(cells, &cell/1) ++ List.duplicate("", width - length(cells))
    "| " <> Enum.join(cells, " | ") <> " |"
  end

  defp cell(""), do: ""

  # Most cells have nothing to replace, and large sheets have millions.
  defp cell(text) do
    text = String.trim(text)
    if plain?(text), do: text, else: escape(text)
  end

  defp plain?(<<c, rest::binary>>) when c not in [?\n, ?|], do: plain?(rest)
  defp plain?(rest), do: rest == ""

  defp escape(text) do
    text |> String.replace(~r/\s*\n\s*/, " ") |> String.replace("|", "\\|")
  end
end
