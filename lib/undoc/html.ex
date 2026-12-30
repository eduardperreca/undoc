defmodule Undoc.Html do
  @moduledoc false
  # HTML to Markdown. DOCX and feeds come through here too: they build the same
  # `{tag, attrs, children}` nodes and call `render/1`. A `{:raw, markdown}`
  # node is copied without escaping.
  #
  # EPUB passes `:image_text`, a function that gives the text of an image from its
  # address.

  import Undoc.Xml, only: [attr: 2]

  @skip ~w(script style head template title meta link)
  @blocks ~w(address article aside body details dd div dl dt fieldset figcaption figure footer
             form header html main nav section summary p)

  # Every list and quote indents all that is in it again, so a few kilobytes of them
  # inside each other would take hours. What is deeper than this has only its text.
  @max_depth 200

  # The parser drops the spaces between two tags, which part words and lines of code.
  # With this character before them they are text like any other.
  @kept "\uFFFF"

  def convert(html, opts) do
    html = html |> Undoc.Text.decode(opts) |> String.replace(~r/>\K(?=\s+<)/, @kept)
    {:ok, document} = Floki.parse_document(html)
    document = shallow(document, @max_depth)
    fun = opts[:image_text]
    document = if fun, do: answers(document, fun), else: document

    nodes =
      case Floki.find(document, "body") do
        [{_, _, nodes} | _] -> nodes
        [] -> document
      end

    # Attributes can have it too.
    nodes |> render() |> String.replace(@kept, "")
  end

  def render(nodes) do
    # Looking behind makes a long run of spaces count once, not from each of them.
    nodes
    |> inner(false)
    |> powers()
    |> String.replace(~r/(?<![ \t])[ \t]+$/m, "")
    |> String.trim()
  end

  # "10" with a raised number is a power, and without a mark "10^19" reads as 1019.
  # Other raised numbers may be footnotes, and stay as they are.
  @raised "\uFFFE"
  @power ~r/((?:[×·⋅∗*x=≈∼~<>≤≥]\s*|(?<![\d.,])(?=10#{@raised}[-−–]))10)#{@raised}([-−–]?\d{1,3})(?!\d)/u

  defp powers(text) do
    if String.contains?(text, @raised),
      do: text |> String.replace(@power, "\\1^\\2") |> String.replace(@raised, ""),
      else: text
  end

  # The text of an image, to go after it.
  def answer(""), do: []
  def answer(text), do: [{:raw, block(text)}]

  # Word and LibreOffice split one bold phrase in many runs. Merged, they give **one phrase**.
  # All the neighbours at once: one by one would take the square of their number.
  def merge([{tag, [], _}, {tag, [], _} | _] = nodes) when tag in ~w(strong em s) do
    {same, rest} = Enum.split_while(nodes, &match?({^tag, [], _}, &1))
    [{tag, [], same |> Enum.flat_map(&elem(&1, 2)) |> merge()} | merge(rest)]
  end

  def merge([node | rest]), do: [node | merge(rest)]
  def merge([]), do: []

  defp shallow(nodes, 0), do: [nodes |> Floki.text(sep: " ") |> String.replace(@kept, "")]

  defp shallow(nodes, left) do
    Enum.map(nodes, fn
      {tag, attrs, nodes} when is_list(nodes) -> {tag, attrs, shallow(nodes, left - 1)}
      text when is_binary(text) -> String.replace(text, @kept, "")
      other -> other
    end)
  end

  defp answers(nodes, fun) do
    Enum.flat_map(nodes, fn
      {tag, _, _} = skipped when tag in @skip -> [skipped]
      {"img", attrs, _} = img -> [img | answer(fun.(attr(attrs, "src") || ""))]
      {tag, attrs, nodes} when is_list(nodes) -> [{tag, attrs, answers(nodes, fun)}]
      other -> [other]
    end)
  end

  defp inner(nodes, true), do: Enum.map_join(nodes, &node(&1, true))
  defp inner(nodes, false), do: nodes |> Enum.map(&node(&1, false)) |> join()

  defp node(text, true) when is_binary(text), do: text

  defp node(text, false) when is_binary(text) do
    text |> String.replace(~r/[ \t\r\n\f]+/, " ") |> String.replace(~r/[*_]/, "\\\\\\0")
  end

  defp node({:raw, markdown}, _), do: markdown
  defp node({tag, _, _}, _) when tag in @skip, do: ""
  defp node({"br", _, _}, _), do: "\n"
  defp node({"sup", _, nodes}, false), do: @raised <> inner(nodes, false)
  defp node({"pre", _, nodes}, _), do: fence(inner(nodes, true))
  defp node({_, _, nodes}, true), do: inner(nodes, true)
  defp node({"hr", _, _}, _), do: block("---")
  defp node({"img", attrs, _}, _), do: image(attrs)

  # A card is a link around a title and some text. The link goes to the title.
  defp node({"a", attrs, nodes}, _) do
    case link_titles(nodes, attrs) do
      ^nodes -> nodes |> inner(false) |> link(attrs)
      nodes -> inner(nodes, false)
    end
  end

  defp node({tag, _, nodes}, _) when tag in ~w(b strong), do: wrap(inner(nodes, false), "**")
  defp node({tag, _, nodes}, _) when tag in ~w(i em), do: wrap(inner(nodes, false), "*")
  defp node({tag, _, nodes}, _) when tag in ~w(s del strike), do: wrap(inner(nodes, false), "~~")
  defp node({tag, _, nodes}, _) when tag in ~w(code kbd samp), do: code(inner(nodes, true))

  defp node({<<"h", n>>, _, nodes}, _) when n in ?1..?6 do
    case nodes |> inner(false) |> one_line() do
      "" -> ""
      text -> block(String.duplicate("#", n - ?0) <> " " <> text)
    end
  end

  defp node({"blockquote", _, nodes}, _) do
    case nodes |> inner(false) |> String.trim() do
      "" -> ""
      text -> block("> " <> String.replace(text, "\n", "\n> "))
    end
  end

  defp node({tag, attrs, nodes}, _) when tag in ~w(ul ol), do: list(tag, attrs, nodes)
  defp node({"li", _, _} = li, _), do: list("ul", [], [li])

  defp node({"table", _, nodes}, _) do
    caption = for {"caption", _, nodes} <- nodes, do: nodes |> inner(false) |> String.trim()
    table = nodes |> rows() |> grid() |> Undoc.Table.render()
    (caption ++ [table]) |> Enum.map(&block/1) |> join()
  end

  defp node({"input", attrs, _}, _) do
    cond do
      attr(attrs, "type") != "checkbox" -> ""
      attr(attrs, "checked") -> "[x] "
      true -> "[ ] "
    end
  end

  defp node({tag, _, nodes}, _) when tag in @blocks do
    nodes |> inner(false) |> String.trim() |> block()
  end

  defp node({tag, _, nodes}, _) when is_binary(tag), do: inner(nodes, false)
  # Comments, doctypes and processing instructions.
  defp node(_other, _), do: ""

  defp block(""), do: ""
  defp block(text), do: "\n\n" <> text <> "\n\n"

  # Joins rendered siblings so that the line breaks around blocks collapse
  # instead of adding up, without touching the inside of any of them.
  defp join(pieces) do
    {text, pending} =
      Enum.reduce(pieces, {[], 0}, fn piece, {acc, pending} ->
        body = String.trim_leading(piece, "\n")
        lead = byte_size(piece) - byte_size(body)
        body = if pending + lead > 0, do: String.trim_leading(body, " "), else: body

        if body == "" do
          {acc, min(pending + lead, 2)}
        else
          trimmed = String.trim_trailing(body, "\n")
          breaks = min(max(pending, lead), 2)
          {[acc, String.duplicate("\n", breaks), trimmed], byte_size(body) - byte_size(trimmed)}
        end
      end)

    IO.iodata_to_binary([text, String.duplicate("\n", pending)])
  end

  # Emphasis markers must touch the text, so spaces move outside of them.
  defp wrap(text, marker) do
    trimmed = String.trim(text)

    if trimmed == "" or String.contains?(trimmed, "\n\n") do
      text
    else
      [before, rest] = String.split(text, trimmed, parts: 2)
      before <> marker <> trimmed <> marker <> rest
    end
  end

  defp one_line(text), do: text |> String.replace(~r/(?<!\s)\s*\n\s*/, " ") |> String.trim()

  defp code(text) do
    text = one_line(text)

    cond do
      text == "" -> ""
      String.contains?(text, "`") -> "`` #{text} ``"
      true -> "`#{text}`"
    end
  end

  defp fence(text) do
    text = text |> String.trim_leading("\n") |> String.trim_trailing()
    if text == "", do: "", else: text |> fence("") |> block()
  end

  # With more backticks than the code has in a row.
  def fence(text, language) do
    longest =
      ~r/`{3,}/
      |> Regex.scan(text)
      |> Enum.map(fn [mark] -> byte_size(mark) end)
      |> Enum.max(fn -> 2 end)

    ticks = String.duplicate("`", longest + 1)
    "#{ticks}#{language}\n#{text}\n#{ticks}"
  end

  defp link_titles(nodes, attrs) do
    Enum.map(nodes, fn
      {<<"h", n>> = tag, own, nodes} when n in ?1..?6 -> {tag, own, [{"a", attrs, nodes}]}
      {tag, own, nodes} when is_list(nodes) -> {tag, own, link_titles(nodes, attrs)}
      other -> other
    end)
  end

  # Links to anything but the web or a path (javascript:, data:) keep the text.
  defp link(text, attrs) do
    href = String.trim(attr(attrs, "href") || "")

    cond do
      String.trim(text) == "" -> text
      href == "" -> text
      href =~ ~r/\A[a-z][a-z0-9+.-]*:/i and not (href =~ ~r/\A(https?|file):/i) -> text
      unescape(text) == href -> "<#{href}>"
      true -> linked(text, one_line(text), url(href) <> title(attrs))
    end
  end

  defp unescape(text), do: text |> String.trim() |> String.replace("\\", "")

  defp linked(text, label, target) do
    lead = if text =~ ~r/\A\s/, do: " ", else: ""
    trail = if text =~ ~r/\s\z/, do: " ", else: ""
    "#{lead}[#{label}](#{target})#{trail}"
  end

  defp image(attrs) do
    src = attr(attrs, "src") || ""
    lazy = attr(attrs, "data-src")
    src = if lazy && (src == "" or data_uri?(src)), do: lazy, else: src
    src = if data_uri?(src), do: hd(String.split(src, ",")) <> "...", else: url(src)
    alt = one_line(attr(attrs, "alt") || "")
    if src == "" and alt == "", do: "", else: "![#{alt}](#{src}#{title(attrs)})"
  end

  defp data_uri?(src), do: src =~ ~r/\Adata:/i

  defp title(attrs) do
    case attr(attrs, "title") do
      title when title in [nil, ""] -> ""
      title -> ~s( "#{title |> one_line() |> String.replace("\"", "\\\"")}")
    end
  end

  defp url(url) do
    url
    |> String.replace(~r/\s/, "%20")
    |> String.replace("(", "%28")
    |> String.replace(")", "%29")
  end

  defp list(tag, attrs, nodes) do
    # Markdown has numbers of up to nine digits.
    start =
      case Integer.parse(attr(attrs, "start") || "1") do
        {n, _} when n in 0..999_999_999 -> n
        _ -> 1
      end

    items =
      for item <- items(nodes, []),
          text = item |> inner(false) |> String.trim(),
          text != "",
          do: text

    items
    |> Enum.with_index(start)
    |> Enum.map_join("\n", fn {text, n} ->
      marker = if tag == "ol", do: "#{n}. ", else: "* "
      # A nested list sits right under its item's text.
      text = String.replace(text, ~r/\n\n(?=(\* |\d+\. ))/, "\n")
      marker <> String.replace(text, "\n", "\n" <> String.duplicate(" ", byte_size(marker)))
    end)
    |> block()
  end

  # What is in a list and in no item, often another list, belongs to the item above.
  defp items([{"li", _, item} | rest], acc), do: items(rest, [Enum.reverse(item) | acc])
  defp items([node | rest], [item | acc]), do: items(rest, [[node | item] | acc])
  defp items([node | rest], []), do: items(rest, [[node]])
  defp items([], acc), do: acc |> Enum.map(&Enum.reverse/1) |> Enum.reverse()

  defp rows(nodes) do
    Enum.flat_map(nodes, fn
      {"tr", _, cells} -> [for({tag, _, _} = cell when tag in ~w(td th) <- cells, do: cell)]
      # Old pages have a form around the rows.
      {tag, _, nodes} when tag != "table" and is_list(nodes) -> rows(nodes)
      _ -> []
    end)
  end

  @max_span 500

  # Expands colspan and rowspan into empty cells so that columns line up.
  # `held` maps a column to the number of rows a cell above still covers.
  defp grid(rows) do
    {rows, _held} =
      Enum.map_reduce(rows, %{}, fn cells, held -> grid_row(cells, 0, held, %{}, []) end)

    Enum.reject(rows, &(&1 == []))
  end

  defp grid_row(cells, column, held, next, acc) do
    case {held, cells} do
      {%{^column => n}, _} ->
        next = if n > 1, do: Map.put(next, column, n - 1), else: next
        grid_row(cells, column + 1, Map.delete(held, column), next, ["" | acc])

      {_, [{_, attrs, nodes} | cells]} ->
        colspan = span(attrs, "colspan")
        # Both at once are rare, and a few bytes would hold thousands of cells.
        rowspan = attrs |> span("rowspan") |> min(max(div(@max_span, colspan), 1))
        columns = column..(column + colspan - 1)

        next =
          if rowspan > 1, do: Map.merge(next, Map.new(columns, &{&1, rowspan - 1})), else: next

        acc = List.duplicate("", colspan - 1) ++ [inner(nodes, false) | acc]
        grid_row(cells, column + colspan, Map.drop(held, Enum.to_list(columns)), next, acc)

      {_, []} ->
        {Enum.reverse(acc), Map.merge(held, next)}
    end
  end

  defp span(attrs, key) do
    case Integer.parse(attr(attrs, key) || "1") do
      {n, _} -> n |> max(1) |> min(100)
      :error -> 1
    end
  end
end
