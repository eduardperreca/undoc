defmodule Undoc.Feed do
  @moduledoc false
  # RSS 2.0 and Atom.

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, text_of: 1]
  alias Undoc.{Html, Xml}

  def convert(binary, _opts) do
    case Xml.parse(binary, prefixes: true) do
      {"rss", _, _} = rss ->
        channel = child(rss, "channel")

        entries =
          for item <- children(channel, "item") do
            body = child(item, "content:encoded") || child(item, "description")
            entry(line(item, "title"), "Published on: ", line(item, "pubDate"), html(body))
          end

        feed(line(channel, "title"), html(child(channel, "description")), entries)

      {"feed", _, _} = atom ->
        entries =
          for entry <- children(atom, "entry") do
            body = atom_text(child(entry, "content") || child(entry, "summary"))
            entry(line(entry, "title"), "Updated on: ", line(entry, "updated"), body)
          end

        feed(line(atom, "title"), line(atom, "subtitle"), entries)
    end
  end

  defp feed(title, subtitle, entries), do: blocks([label("# ", title), subtitle | entries])

  defp entry(title, label, date, body),
    do: blocks([label("## ", title), label(label, date), body])

  defp label(_label, ""), do: ""
  defp label(label, text), do: label <> text

  defp blocks(parts), do: parts |> Enum.reject(&(&1 == "")) |> Enum.join("\n\n")

  defp line(node, name) do
    node |> child(name) |> text_of() |> String.split() |> Enum.join(" ")
  end

  defp html(node), do: node |> text_of() |> Html.convert([])

  defp atom_text(nil), do: ""

  defp atom_text({_, _, nodes} = node) do
    case attr(node, "type") do
      "xhtml" -> Html.render(nodes)
      "html" -> html(node)
      _ -> String.trim(text_of(node))
    end
  end
end
