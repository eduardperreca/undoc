defmodule Undoc.Epub do
  @moduledoc false

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, find: 2, text_of: 1]
  alias Undoc.{Html, Package, Zip}

  @metadata [
    {"Title", "title"},
    {"Authors", "creator"},
    {"Language", "language"},
    {"Publisher", "publisher"},
    {"Date", "date"},
    {"Description", "description"},
    {"Identifier", "identifier"}
  ]

  def convert(binary, opts) do
    zip = Zip.open(binary, opts[:max_size])

    opf_path =
      zip
      |> Package.xml("META-INF/container.xml")
      |> find("rootfile")
      |> hd()
      |> attr("full-path")

    opf = Package.xml(zip, opf_path)

    hrefs =
      for item <- find(opf, "item"), into: %{}, do: {attr(item, "id"), attr(item, "href")}

    chapters =
      for ref <- find(opf, "itemref"),
          href = hrefs[attr(ref, "idref")],
          html = Zip.read(zip, Package.resolve(opf_path, URI.decode(href))),
          do: Html.convert(html, opts)

    Enum.join([metadata(child(opf, "metadata")) | chapters], "\n\n")
  end

  defp metadata(node) do
    for {label, name} <- @metadata,
        values = node |> children(name) |> Enum.map(&String.trim(text_of(&1))),
        value = values |> Enum.reject(&(&1 == "")) |> Enum.join(", "),
        value != "" do
      "**#{label}:** #{value}"
    end
    |> Enum.join("\n")
  end
end
