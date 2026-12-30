defmodule Undoc.Pptx do
  @moduledoc false

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, find: 2, text_of: 1]
  alias Undoc.{Budget, Images, Package, Table, Zip}

  def convert(binary, opts), do: binary |> pages(opts) |> Enum.join("\n\n")

  # One text per slide.
  def pages(binary, opts) do
    zip = Zip.open(binary, opts[:budget])
    main = Package.main(zip, "ppt/presentation.xml")
    rels = Package.rels(zip, main)

    zip
    |> Package.xml(main)
    |> child("sldIdLst")
    |> children("sldId")
    |> Enum.map(&elem(rels[attr(&1, "r:id")], 1))
    |> Enum.with_index(1)
    |> Enum.map(fn {path, number} ->
      "<!-- Slide number: #{number} -->\n" <> slide(zip, path, opts[:images])
    end)
  end

  defp slide(zip, path, images) do
    rels = Package.rels(zip, path)

    content =
      zip
      |> Package.xml(path)
      |> child(["cSld", "spTree"])
      |> shapes(%{zip: zip, rels: rels, images: images})
      |> String.replace(~r/\n{3,}/, "\n\n")
      |> String.trim()

    notes =
      for {"notesSlide", notes_path} <- Map.values(rels),
          shape <- zip |> Package.xml(notes_path) |> find("sp"),
          placeholder(shape) == "body",
          text = shape |> child("txBody") |> body_text() |> String.trim(),
          text != "",
          do: "\n\n### Notes:\n" <> text

    "#{content}#{notes}"
  end

  # Reading order is top to bottom, then left to right. A shape without a
  # position takes it from the slide layout and is read first.
  defp shapes({_, _, nodes}, context) do
    nodes
    |> Enum.filter(&is_tuple/1)
    |> Enum.sort_by(&position/1)
    |> Enum.map_join(&shape(&1, context))
  end

  defp position(shape) do
    offset =
      child(shape, ["spPr", "xfrm", "off"]) || child(shape, ["grpSpPr", "xfrm", "off"]) ||
        child(shape, ["xfrm", "off"])

    case offset do
      nil -> {-1.0e12, 0}
      offset -> {String.to_integer(attr(offset, "y")), String.to_integer(attr(offset, "x"))}
    end
  end

  defp shape({"grpSp", _, _} = group, context), do: shapes(group, context)

  defp shape({"AlternateContent", _, _} = node, context) do
    shapes(child(node, "Choice") || child(node, "Fallback"), context)
  end

  defp shape({"sp", _, _} = shape, _context) do
    text = shape |> child("txBody") |> body_text()

    cond do
      String.trim(text) == "" -> ""
      placeholder(shape) in ~w(title ctrTitle) -> "# " <> String.replace(text, "\n", " ") <> "\n"
      true -> text <> "\n"
    end
  end

  defp shape({"pic", _, _} = picture, context) do
    properties = child(picture, ["nvPicPr", "cNvPr"])
    description = String.trim(attr(properties, "descr") || "")
    alt = if description == "", do: attr(properties, "name"), else: description
    blip = child(picture, ["blipFill", "blip"])
    svg = blip |> find("svgBlip") |> List.first()

    {file, text} =
      case context.rels[attr(blip, "r:embed") || attr(svg, "r:embed")] do
        {_, path} ->
          text = Images.text(context.images, path, fn -> Zip.read(context.zip, path) end)
          {Path.basename(path), text}

        nil ->
          {"", ""}
      end

    text = if text == "", do: "", else: "\n#{text}\n\n"
    "\n![#{String.replace(alt || "", ~r/[\s\[\]]+/, " ")}](#{file})\n#{text}"
  end

  defp shape({"graphicFrame", _, _} = frame, context) do
    data = child(frame, ["graphic", "graphicData"])

    cond do
      table = child(data, "tbl") ->
        "\n" <> (table |> children("tr") |> Enum.map(&cells/1) |> Table.render()) <> "\n\n"

      chart = child(data, "chart") ->
        {_, path} = context.rels[attr(chart, "r:id")]
        context.zip |> Package.xml(path) |> chart(context.zip.budget)

      true ->
        ""
    end
  end

  defp shape(_other, _context), do: ""

  defp cells(row) do
    for cell <- children(row, "tc"), do: cell |> child("txBody") |> body_text()
  end

  defp placeholder(shape) do
    case child(shape, ["nvSpPr", "nvPr", "ph"]) do
      nil -> nil
      ph -> attr(ph, "type") || "obj"
    end
  end

  defp body_text(body) do
    body
    |> children("p")
    |> Enum.map_join("\n", fn {_, _, nodes} ->
      Enum.map_join(nodes, fn
        {tag, _, _} = run when tag in ~w(r fld) -> run |> child("t") |> text_of()
        {"br", _, _} -> "\n"
        _ -> ""
      end)
    end)
  end

  # The values Office caches in the chart, one column per series.
  defp chart(xml, budget) do
    series = find(xml, "ser")
    title = xml |> child(["chart", "title"]) |> find("t") |> Enum.map_join(&text_of/1)
    columns = Enum.map(series, &points(child(&1, "val") || child(&1, "yVal")))

    categories =
      series |> List.first() |> then(&categories(child(&1, "cat") || child(&1, "xVal")))

    indexes = [categories | columns] |> Enum.flat_map(&Map.keys/1) |> Enum.uniq() |> Enum.sort()
    # Each series could have points of its own. An empty cell takes 16 bytes in memory.
    Budget.spend(budget, :made, 16 * length(indexes) * length(series))

    header = ["Category" | Enum.map(series, &(&1 |> child("tx") |> find("v") |> first_text()))]
    rows = for i <- indexes, do: Enum.map([categories | columns], &Map.get(&1, i, ""))

    heading = if title == "", do: "### Chart", else: "### Chart: " <> title
    "\n#{heading}\n\n#{Table.render([header | rows])}\n\n"
  end

  # Categories can be in groups ("2024", then "Q1"): the first level is the innermost,
  # and a name in the others goes on until the next one. More than a few levels are
  # not a chart that anyone reads.
  defp categories(node) do
    case node |> find("lvl") |> Enum.take(5) |> Enum.map(&points/1) do
      [] ->
        points(node)

      levels ->
        indexes = levels |> Enum.flat_map(&Map.keys/1) |> Enum.uniq() |> Enum.sort()
        [inner | outer] = levels
        outer = for level <- Enum.reverse(outer), do: carry(level, indexes)

        for {i, names} <-
              Enum.zip(indexes, Enum.zip_with(outer ++ [Enum.map(indexes, &inner[&1])], & &1)),
            into: %{},
            do: {i, names |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" ")}
    end
  end

  defp carry(level, indexes), do: Enum.scan([nil | indexes], &Map.get(level, &1, &2)) |> tl()

  defp points(node) do
    for point <- find(node, "pt"), into: %{} do
      {String.to_integer(attr(point, "idx")), point |> child("v") |> text_of()}
    end
  end

  defp first_text(nodes), do: nodes |> List.first() |> text_of()
end
