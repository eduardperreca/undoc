defmodule Undoc.Epub do
  @moduledoc false

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, find: 2, text_of: 1]
  alias Undoc.{Html, Images, Package, Zip}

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
          path = Package.resolve(opf_path, URI.decode(href)),
          html = Zip.read(zip, path),
          do: Html.convert(html, image_text: image_text(zip, path, opts[:images]))

    Enum.join([metadata(child(opf, "metadata")) | chapters], "\n\n")
  end

  # Gives the text of an image from its address in the chapter at `path`.
  defp image_text(_zip, _path, nil), do: nil

  defp image_text(zip, path, images) do
    fn src ->
      # URI.decode/1 raises on a "%" that is only a character.
      src = if src =~ ~r/%(?![0-9a-f]{2})/i, do: src, else: URI.decode(src)
      image = Package.resolve(path, src)
      Images.text(images, image, fn -> Zip.read(zip, image) end)
    end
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
