defmodule Undoc.Pdf.Link do
  @moduledoc false
  # Links to the web. A PDF has them apart from the text, as areas of the page with an
  # address: the text that lies in one is the text of the link.

  alias Undoc.{Budget, Html}
  alias Undoc.Pdf.{Bidi, Table}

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
        others = MapSet.new(others, & &1.at)
        Enum.map(tables, &table(&1, linked, all, others))
    end
  end

  defp table(table, linked, all, others) do
    if Enum.any?(linked, &inside?(&1, table)) do
      runs = Enum.filter(all, &(inside?(&1, table) and &1.at not in others))
      %{table | text: within(runs, table.text)}
    else
      table
    end
  end

  # Text made from `runs`, with their links. The same words can be there without a link,
  # or with another: from the end, the place of a link is the same among the runs. From
  # the start it may not be, as one title can be over several columns.
  # ponytail: takes the lines of a row one by one, so words that are twice in a row, in
  # cells of several lines, can change places. Mark the runs before the cells are made if
  # real files have that.
  defp within(runs, text) do
    phrases =
      runs
      |> Enum.chunk_while([], &phrase/2, &{:cont, &1, []})
      |> Enum.reject(&(&1 == []))
      |> Enum.map(fn [%{link: link, y: y, size: size} | _] = runs ->
        label = runs |> Enum.sort_by(& &1.x) |> Table.line_text() |> String.replace("|", "\\|")
        %{link: link, label: label, x: hd(runs).x, y: y, size: size}
      end)
      |> Enum.sort(before(Bidi.mostly_rtl?(text)))

    {all, _} =
      Enum.map_reduce(phrases, 0, fn phrase, at ->
        {Map.put(phrase, :at, at), at + byte_size(phrase.label) + 1}
      end)

    words = Enum.map_join(phrases, "\n", & &1.label)

    all
    # A comma or a bracket next to the words is no link.
    |> Enum.filter(&(&1.link != nil and &1.label =~ ~r/[\p{L}\p{N}]/u))
    |> Enum.take(@max_areas)
    |> Enum.flat_map(fn %{label: label, link: url, at: at} ->
      whole = whole(label)
      after_it = whole |> Regex.scan(words, return: :index, offset: at) |> length()
      places = Regex.scan(whole, text, return: :index)

      case Enum.at(places, -after_it) || List.first(places) do
        [{from, size}] -> [{from, size, link(label, url)}]
        nil -> []
      end
    end)
    |> Enum.sort()
    |> insert(text, 0)
    |> IO.iodata_to_binary()
  end

  defp before(rtl?) do
    fn a, b ->
      cond do
        abs(a.y - b.y) > max(a.size, b.size) * 0.5 -> a.y > b.y
        rtl? -> a.x >= b.x
        true -> a.x <= b.x
      end
    end
  end

  # Of two links in one place, the first one stays.
  defp insert([{from, _, _} | rest], text, at) when from < at, do: insert(rest, text, at)

  defp insert([{from, size, link} | rest], text, at),
    do: [binary_part(text, at, from - at), link | insert(rest, text, from + size)]

  defp insert([], text, at), do: [binary_part(text, at, byte_size(text) - at)]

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
end
