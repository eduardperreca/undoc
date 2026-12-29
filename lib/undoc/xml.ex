defmodule Undoc.Xml do
  @moduledoc false
  # XML to `{name, attrs, children}` tuples, the shape Floki uses for HTML.
  # Element names lose their prefix unless `prefixes: true`, because producers
  # disagree on it (`<row>` or `<x:row>`). Attribute names keep theirs.
  #
  # The SAX parser is used rather than :xmerl_scan since that one makes an atom
  # for every name in the document. Entity declarations are refused.

  def parse(binary, opts \\ []) do
    prefixes? = Keyword.get(opts, :prefixes, false)

    result =
      :xmerl_sax_parser.stream(unicode(binary), [
        :disallow_entities,
        :skip_external_dtd,
        event_fun: fn event, _location, stack -> event(event, stack, prefixes?) end,
        event_state: [{nil, [], []}]
      ])

    case result do
      {:ok, [{nil, [], children}], _rest} -> Enum.find(children, &is_tuple/1)
      _ -> raise Undoc.Error, reason: {:malformed, :xml}
    end
  end

  # The parser knows Unicode and Latin-1 only.
  defp unicode(binary) do
    if name = Undoc.Text.declared(binary) do
      [_declaration, body] = :binary.split(binary, "?>")
      Undoc.Charset.decode(body, name)
    else
      binary
    end
  end

  defp event({:startElement, _uri, local, {prefix, _}, attrs}, stack, prefixes?) do
    name = if prefixes?, do: qualified(prefix, local), else: to_string(local)
    attrs = for {_uri, prefix, key, value} <- attrs, do: {qualified(prefix, key), text(value)}
    [{name, attrs, []} | stack]
  end

  defp event({:endElement, _, _, _}, [{name, attrs, children}, parent | stack], _) do
    {parent_name, parent_attrs, siblings} = parent
    [{parent_name, parent_attrs, [{name, attrs, Enum.reverse(children)} | siblings]} | stack]
  end

  defp event({kind, chars}, [{name, attrs, children} | stack], _)
       when kind in [:characters, :ignorableWhitespace],
       do: [{name, attrs, [text(chars) | children]} | stack]

  defp event(_event, stack, _), do: stack

  defp qualified([], name), do: to_string(name)
  defp qualified(prefix, name), do: "#{prefix}:#{name}"

  defp text(chars), do: :unicode.characters_to_binary(chars)

  def attr({_, attrs, _}, key), do: attr(attrs, key)
  def attr(nil, _key), do: nil

  def attr(attrs, key) do
    case List.keyfind(attrs, key, 0) do
      {_, value} -> value
      nil -> nil
    end
  end

  # Direct children by name.
  def children(nil, _name), do: []
  def children({_, _, nodes}, name), do: for({^name, _, _} = node <- nodes, do: node)

  # Follows a path of direct children: child(p, ["pPr", "pStyle"]).
  def child(node, path) do
    path |> List.wrap() |> Enum.reduce(node, &(&2 |> children(&1) |> List.first()))
  end

  # All descendants by name, in document order.
  def find({_, _, nodes}, name) do
    Enum.flat_map(nodes, fn
      {^name, _, _} = node -> [node | find(node, name)]
      node when is_tuple(node) -> find(node, name)
      _ -> []
    end)
  end

  def find(nil, _name), do: []

  def text_of(nil), do: ""
  def text_of(text) when is_binary(text), do: text
  def text_of({_, _, nodes}), do: Enum.map_join(nodes, &text_of/1)
end
