defmodule Undoc.Pdf.Link do
  @moduledoc false
  # Links to the web. A PDF has them apart from the text, as areas of the page with an
  # address: the text that lies in one is the text of the link.

  alias Undoc.{Budget, Html}
  alias Undoc.Pdf.Table

  # Every run is compared with every area.
  # ponytail: the links after these have only their text. Sort the areas by height if a
  # real page has more.
  @max_areas 500
  @max_annotations 5000
  # Longer than any that browsers take.
  @max_url 2000

  # As {address, corners}, from the annotations of a page. Links to other pages of the
  # file, and anything that isn't the web, are left out.
  def areas(annotations, get) do
    areas =
      for annotation <- annotations |> List.wrap() |> Enum.take(@max_annotations),
          %{"Subtype" => {:name, "Link"}} = dict <- [get.(annotation)],
          %{"URI" => uri} <- [get.(dict["A"])],
          {:string, url} when byte_size(url) <= @max_url <- [get.(uri)],
          url = url |> String.replace_invalid("") |> String.trim(),
          url =~ ~r/\Ahttps?:\/\/\S/i,
          url = url |> Html.url() |> String.replace("|", "%7C"),
          corners <- lines(get.(dict["QuadPoints"])) || [dict["Rect"]],
          do: {url, corners}

    Enum.take(areas, @max_areas)
  end

  # A link over two lines can have a box for each, as four points. The one around both
  # has other text in it.
  defp lines([_, _, _, _, _, _, _, _ | _] = points) do
    points = Enum.take(points, 8 * @max_areas)

    if Enum.all?(points, &is_number/1) do
      for [_, _, _, _, _, _, _, _] = line <- Enum.chunk_every(points, 8) do
        {left, right} = line |> Enum.take_every(2) |> Enum.min_max()
        {bottom, top} = line |> tl() |> Enum.take_every(2) |> Enum.min_max()
        [left, bottom, right, top]
      end
    end
  end

  defp lines(_), do: nil

  # Puts the address in the runs that lie in one of the areas.
  def mark([], runs, _budget), do: runs

  def mark(areas, runs, budget) do
    {runs, _} =
      Enum.map_reduce(runs, nil, fn run, last ->
        link = if point = on_page(run), do: at(point, areas)
        # Each time that it starts, a link writes its address.
        if link != nil and link != last, do: Budget.spend(budget, :made, byte_size(link))
        {%{run | link: link}, link}
      end)

    runs
  end

  defp at({x, y}, areas) do
    Enum.find_value(areas, fn {url, {left, bottom, right, top}} ->
      if x >= left and x <= right and y >= bottom and y <= top, do: url
    end)
  end

  # The positions of runs are along the direction of their text.
  defp on_page(%{angle: {a, b}} = run) when a == 0 or b == 0 do
    {x, y} = middle(run)
    {(x * a - y * b) / 10, (x * b + y * a) / 10}
  end

  defp on_page(_slanted), do: nil

  defp middle(run), do: {run.x + run.width / 2, run.y + run.size * 0.3}

  # What `text/1` takes for a line from right to left, where the words of `text` are not
  # in the order of the runs.
  def line(text, runs) do
    case runs |> Enum.reject(&blank?(&1.text)) |> Enum.uniq_by(& &1.link) do
      [%{link: link}] -> {link, text}
      _ -> {:done, within(runs, text)}
    end
  end

  # Markdown from `{link, text}`, last one first, or nil if there is no link.
  def text(parts) do
    if Enum.any?(parts, &elem(&1, 0)) do
      parts
      |> Enum.reverse()
      |> Enum.chunk_by(&elem(&1, 0))
      |> Enum.map(fn [{link, _} | _] = parts ->
        {link, parts |> Enum.map(&elem(&1, 1)) |> IO.iodata_to_binary()}
      end)
      |> rejoin()
      |> Enum.map_join(fn {link, text} -> markdown(text, link) end)
      # Many write addresses in these already.
      |> String.replace(~r/<(<https?:[^<>\s]*>)>/, "\\1")
    end
  end

  # The space at the end of a line is often in none of the areas.
  defp rejoin([{link, a}, {nil, space}, {link, b} | rest] = parts) when is_binary(link) do
    if blank?(space),
      do: rejoin([{link, a <> space <> b} | rest]),
      else: Enum.take(parts, 2) ++ rejoin([{link, b} | rest])
  end

  defp rejoin([part | rest]), do: [part | rejoin(rest)]
  defp rejoin([]), do: []

  defp blank?(text), do: String.trim(text) == ""

  defp markdown(text, link) when link in [nil, :done], do: text

  defp markdown(text, url) do
    case String.trim(text) do
      "" ->
        text

      label ->
        [before, rest] = String.split(text, label, parts: 2)
        before <> link(label, url) <> rest
    end
  end

  # An address over two lines is whole again.
  defp link(label, url) do
    if label |> String.replace(~r/\s+/u, "") |> Html.url() |> same?(url),
      do: "<#{url}>",
      else: "[#{label}](#{url})"
  end

  defp same?(a, b), do: String.trim_trailing(a, "/") == String.trim_trailing(b, "/")

  # The cells of a table are text already, so its links are looked for in there, one line
  # of a cell after the other. `all` are the runs of the page, and `others` those that
  # are in no table.
  def tables(tables, all, others) do
    case Enum.filter(all, & &1.link) do
      [] ->
        tables

      linked ->
        others = for %{link: link, at: at} when link != nil <- others, into: MapSet.new(), do: at
        linked = Enum.reject(linked, &(&1.at in others))
        Enum.map(tables, &table(&1, linked))
    end
  end

  defp table(table, linked),
    do: %{table | text: linked |> Enum.filter(&inside?(&1, table)) |> within(table.text)}

  # Text made from `runs`, with their links.
  defp within(runs, text) do
    runs
    |> Enum.chunk_while([], &phrase/2, &{:cont, &1, []})
    |> Enum.filter(&match?([%{link: link} | _] when link != nil, &1))
    |> Enum.take(@max_areas)
    |> Enum.reduce([text], fn [%{link: url} | _] = runs, parts ->
      label = runs |> Enum.sort_by(& &1.x) |> Table.line_text() |> String.replace("|", "\\|")

      # A comma or a bracket next to the words is no link.
      if label =~ ~r/[\p{L}\p{N}]/u,
        do: put(parts, whole(label), link(label, url)),
        else: parts
    end)
    |> Enum.map_join(fn part -> if is_tuple(part), do: elem(part, 0), else: part end)
  end

  defp whole(label), do: ~r/(?<![\p{L}\p{N}])#{Regex.escape(label)}(?![\p{L}\p{N}])/u

  defp inside?(run, table) do
    {x, y} = middle(run)

    run.angle == table.angle and x >= table.left - 1 and x <= table.right + 1 and
      y >= table.bottom - 1 and y <= table.top + 1
  end

  defp phrase(run, []), do: {:cont, [run]}

  defp phrase(run, [last | _] = runs) do
    near? =
      run.link == last.link and abs(run.y - last.y) < run.size * 0.5 and
        max(run.x - last.x - last.width, last.x - run.x - run.width) < run.size * 1.2

    if near?, do: {:cont, [run | runs]}, else: {:cont, runs, [run]}
  end

  # What is a link already is in a tuple, not to be looked at again.
  defp put([text | rest], label, link) when is_binary(text) do
    case Regex.split(label, text, parts: 2) do
      [before, later] -> [before, {link}, later | rest]
      _ -> [text | put(rest, label, link)]
    end
  end

  defp put([done | rest], label, link), do: [done | put(rest, label, link)]
  defp put([], _label, _link), do: []
end
