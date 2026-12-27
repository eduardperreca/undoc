defmodule Undoc.Math do
  @moduledoc false
  # Office Math (OMML) to LaTeX, for the constructs Word's equation editor
  # makes most. Anything else keeps its text.

  import Undoc.Xml, only: [attr: 2, children: 2, child: 2, text_of: 1]

  @nary %{"∑" => "\\sum", "∏" => "\\prod", "∫" => "\\int", "∮" => "\\oint", "⋃" => "\\bigcup"}
  @functions ~w(sin cos tan log ln exp lim max min det gcd arcsin arccos arctan sinh cosh tanh)

  def latex(nil), do: ""

  def latex({"t", _, _} = t), do: t |> text_of() |> String.replace(~r/[%#&_{}$]/, "\\\\\\0")
  def latex({"f", _, _} = n), do: "\\frac{#{part(n, "num")}}{#{part(n, "den")}}"
  def latex({"sSup", _, _} = n), do: "#{base(n)}^{#{part(n, "sup")}}"
  def latex({"sSub", _, _} = n), do: "#{base(n)}_{#{part(n, "sub")}}"

  def latex({"sSubSup", _, _} = n),
    do: "#{base(n)}_{#{part(n, "sub")}}^{#{part(n, "sup")}}"

  def latex({"rad", _, _} = n) do
    case part(n, "deg") do
      "" -> "\\sqrt{#{base(n)}}"
      degree -> "\\sqrt[#{degree}]{#{base(n)}}"
    end
  end

  def latex({"nary", _, _} = n) do
    char = n |> child(["naryPr", "chr"]) |> attr("m:val") || "∫"
    sub = part(n, "sub")
    sup = part(n, "sup")

    Map.get(@nary, char, char) <>
      if(sub == "", do: "", else: "_{#{sub}}") <>
      if(sup == "", do: "", else: "^{#{sup}}") <> " " <> base(n)
  end

  def latex({"func", _, _} = n) do
    name = part(n, "fName")
    "#{Regex.replace(~r/\A(#{Enum.join(@functions, "|")})(?![a-z])/, name, "\\\\\\1")} #{base(n)}"
  end

  def latex({"d", _, _} = n) do
    open = n |> child(["dPr", "begChr"]) |> attr("m:val") || "("
    close = n |> child(["dPr", "endChr"]) |> attr("m:val") || ")"
    content = n |> children("e") |> Enum.map_join(", ", &latex/1)
    "\\left#{delimiter(open)}#{content}\\right#{delimiter(close)}"
  end

  def latex({"m", _, _} = n) do
    rows =
      for row <- children(n, "mr"), do: row |> children("e") |> Enum.map_join(" & ", &latex/1)

    "\\begin{matrix}#{Enum.join(rows, " \\\\ ")}\\end{matrix}"
  end

  def latex({_, _, nodes}), do: Enum.map_join(nodes, &latex/1)
  # Text outside <m:t> is only the file's indentation.
  def latex(_text), do: ""

  defp part(node, name), do: node |> child(name) |> latex()
  defp base(node), do: part(node, "e")

  defp delimiter(""), do: "."
  defp delimiter(char) when char in ["{", "}"], do: "\\" <> char
  defp delimiter(char), do: char
end
