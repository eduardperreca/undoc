defmodule Undoc.Package do
  @moduledoc false
  # Part lookup shared by the zipped XML formats (Office Open XML and EPUB).

  import Undoc.Xml, only: [attr: 2, children: 2]
  alias Undoc.{Xml, Zip}

  def xml(zip, name, opts \\ []) do
    with binary when is_binary(binary) <- Zip.read(zip, name), do: Xml.parse(binary, opts)
  end

  # Relationships of a part: %{"rId1" => {"image", "word/media/image1.png"}}
  def rels(zip, part) do
    file = Path.join([Path.dirname(part), "_rels", Path.basename(part) <> ".rels"])

    for rel <- children(xml(zip, file), "Relationship"), into: %{} do
      target = attr(rel, "Target") || ""
      external? = attr(rel, "TargetMode") == "External"
      type = rel |> attr("Type") |> to_string() |> Path.basename()
      {attr(rel, "Id"), {type, if(external?, do: target, else: resolve(part, target))}}
    end
  end

  # Resolves an href found in `part`: ("ppt/slides/s1.xml", "../media/a.png").
  def resolve(_part, "/" <> absolute), do: absolute

  def resolve(part, href) do
    (Path.split(Path.dirname(part)) ++ Path.split(href))
    |> Enum.reduce([], fn
      ".", acc -> acc
      "..", acc -> Enum.drop(acc, 1)
      segment, acc -> [segment | acc]
    end)
    |> Enum.reverse()
    |> Enum.join("/")
  end
end
