defmodule Undoc.Table do
  @moduledoc false

  alias Undoc.Budget

  # A GFM table from rows of strings. The first row is the header, since GFM
  # can't express a table without one.
  def render([]), do: ""

  def render([header | body] = rows) do
    widths = Enum.map(rows, &length/1)
    width = Enum.max(widths)
    # GFM lets rows be short. They are filled up to look right, unless that is most
    # of the output: one long row above many short ones would make gigabytes.
    filled = if width * length(rows) <= 10_000 + 20 * Enum.sum(widths), do: width, else: 0
    table([row(header, width) | Enum.map(body, &row(&1, filled))], width)
  end

  defp table([header | body], width),
    do: Enum.join([header, row(List.duplicate("---", width), width) | body], "\n")

  # A sheet from rows as %{column => text}. Rows and columns with nothing in them
  # are dropped: a stray cell in the corner of a sheet would otherwise give
  # millions of empty ones. Cells on a diagonal still do, and so does a long text
  # that many of them share, so the size is counted first.
  def sheet(name, rows, budget) do
    rows = Enum.reject(rows, &(&1 == %{}))
    columns = rows |> Enum.reduce(%{}, &Map.merge(&2, &1)) |> Map.keys() |> Enum.sort()
    text = for row <- rows, {_, text} <- row, reduce: 0, do: (size -> size + byte_size(text))
    Budget.spend(budget, :made, text + 3 * length(rows) * length(columns))

    # Row by row, since the empty cells of all of them would take more memory than the text.
    rows = Enum.map(rows, fn row -> columns |> Enum.map(&Map.get(row, &1, "")) |> row(0) end)
    "## #{name}\n\n" <> if(rows == [], do: "", else: table(rows, length(columns)))
  end

  defp row(cells, width) do
    cells = Enum.map(cells, &cell/1) ++ List.duplicate("", max(width - length(cells), 0))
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
    text |> String.replace(~r/(?<!\s)\s*\n\s*/, " ") |> String.replace("|", "\\|")
  end
end
