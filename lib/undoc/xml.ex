defmodule Undoc.Xml do
  @moduledoc false
  # XML to `{name, attrs, children}` tuples, the shape Floki uses for HTML.
  # Element names lose their prefix unless `prefixes: true`, because producers
  # disagree on it (`<row>` or `<x:row>`). Attribute names keep theirs.
  #
  # `each: {name, fun}` puts what `fun` makes of an element in its place as soon as
  # it ends, so that the rows of a large sheet are never all in memory.
  #
  # The parser of OTP takes most of the time on large spreadsheets, and
  # :xmerl_scan makes an atom for every name in the document. This one reads what
  # documents have, and refuses entity declarations.

  @space [?\s, ?\t, ?\n, ?\r]
  @name_end [?\s, ?\t, ?\n, ?\r, ?/, ?>, ?=, ?<]

  def parse(binary, opts \\ []) do
    # The parent of the root collects it.
    binary
    |> Undoc.Text.decode()
    |> content([{nil, [], []}], 0, {opts[:prefixes] || false, opts[:each]})
  end

  defp malformed, do: raise(Undoc.Error, reason: {:malformed, :xml})

  # As many elements inside each other as libxml2 allows. Converters copy the text of an
  # element into the one around it, so depth times size is the work a file asks for.
  @max_depth 256

  defp content(text, stack, depth, opts) do
    case text_size(text, 0) do
      0 when text == "" ->
        finish(stack)

      0 ->
        text |> from(1) |> markup(stack, depth, opts)

      size when size == byte_size(text) ->
        stack |> add(unescape(text)) |> finish()

      size ->
        stack = add(stack, text |> part(size) |> unescape())
        text |> from(size + 1) |> markup(stack, depth, opts)
    end
  end

  # Byte by byte, since what is between two marks is short: :binary.match/2 takes
  # longer to start than this to end.
  defp text_size(<<c, rest::binary>>, size) when c != ?<, do: text_size(rest, size + 1)
  defp text_size(_rest, size), do: size

  defp finish([{nil, [], nodes}]), do: root(nodes)
  defp finish(_stack), do: malformed()

  defp root(nodes), do: nodes |> Enum.reverse() |> Enum.find(&is_tuple/1) || malformed()

  defp markup("/" <> rest, [{name, attrs, nodes}, parent | stack], depth, opts) do
    {closed, rest} = name(rest, 0, rest)
    same? = local(closed, opts) == name

    case skip(rest) do
      ">" <> rest when same? ->
        stack = add([parent | stack], done({name, attrs, Enum.reverse(nodes)}, opts))
        content(rest, stack, depth - 1, opts)

      _ ->
        malformed()
    end
  end

  defp markup("/" <> _, _stack, _depth, _opts), do: malformed()

  defp markup("?" <> rest, stack, depth, opts),
    do: rest |> past("?>") |> content(stack, depth, opts)

  defp markup("!--" <> rest, stack, depth, opts),
    do: rest |> past("-->") |> content(stack, depth, opts)

  defp markup("![CDATA[" <> rest, stack, depth, opts) do
    case :binary.split(rest, "]]>") do
      [text, rest] -> content(rest, add(stack, text), depth, opts)
      _ -> malformed()
    end
  end

  # Declarations between brackets are where entities are made.
  defp markup("!DOCTYPE" <> rest, stack, depth, opts) do
    case :binary.match(rest, [">", "["]) do
      {at, 1} -> rest |> from(at) |> doctype(stack, depth, opts)
      _ -> malformed()
    end
  end

  defp markup(rest, stack, depth, opts), do: element(rest, stack, depth, opts)

  defp doctype(">" <> rest, stack, depth, opts), do: content(rest, stack, depth, opts)
  defp doctype(_declarations, _stack, _depth, _opts), do: malformed()

  defp element(rest, stack, depth, opts) do
    {name, rest} = name(rest, 0, rest)
    if name == "" or depth == @max_depth, do: malformed()
    name = local(name, opts)

    case attrs(rest, []) do
      {attrs, ">" <> rest} ->
        content(rest, [{name, attrs, []} | stack], depth + 1, opts)

      {attrs, "/>" <> rest} ->
        content(rest, add(stack, done({name, attrs, []}, opts)), depth, opts)

      _ ->
        malformed()
    end
  end

  defp add([{name, attrs, nodes} | stack], node), do: [{name, attrs, [node | nodes]} | stack]

  defp done({name, _, _} = node, {_, {name, fun}}), do: fun.(node)
  defp done(node, _opts), do: node

  defp local(name, {true, _}), do: name
  defp local(name, _opts), do: after_prefix(name, name)

  defp after_prefix(<<?:, rest::binary>>, _whole), do: rest
  defp after_prefix(<<_, rest::binary>>, whole), do: after_prefix(rest, whole)
  defp after_prefix("", whole), do: whole

  defp name(<<c, rest::binary>>, size, whole) when c not in @name_end,
    do: name(rest, size + 1, whole)

  defp name(rest, size, whole), do: {part(whole, size), rest}

  defp attrs(text, acc) do
    case skip(text) do
      <<c, _::binary>> = rest when c in [?/, ?>] ->
        {Enum.reverse(acc), rest}

      rest ->
        {name, rest} = name(rest, 0, rest)

        with true <- name != "",
             "=" <> rest <- skip(rest),
             <<quote, rest::binary>> when quote in [?", ?'] <- skip(rest),
             size when size < byte_size(rest) <- value_size(rest, quote, 0) do
          attrs(from(rest, size + 1), [{name, rest |> part(size) |> unescape()} | acc])
        else
          _ -> malformed()
        end
    end
  end

  defp value_size(<<c, rest::binary>>, quote, size) when c != quote,
    do: value_size(rest, quote, size + 1)

  defp value_size(_rest, _quote, size), do: size

  defp skip(<<c, rest::binary>>) when c in @space, do: skip(rest)
  defp skip(rest), do: rest

  defp past(text, mark) do
    case :binary.split(text, mark) do
      [_, rest] -> rest
      _ -> malformed()
    end
  end

  defp part(binary, size), do: binary_part(binary, 0, size)
  defp from(binary, at), do: binary_part(binary, at, byte_size(binary) - at)

  defp unescape(text), do: if(plain?(text), do: text, else: replace(text))

  defp plain?(<<c, rest::binary>>) when c != ?& and c != ?\r, do: plain?(rest)
  defp plain?(rest), do: rest == ""

  defp replace(text) do
    [first | rest] = text |> String.replace(["\r\n", "\r"], "\n") |> String.split("&")
    IO.iodata_to_binary([first | Enum.map(rest, &entity/1)])
  end

  defp entity(text) do
    case :binary.split(text, ";") do
      [name, rest] -> [character(name), rest]
      _ -> malformed()
    end
  end

  defp character("amp"), do: "&"
  defp character("lt"), do: "<"
  defp character("gt"), do: ">"
  defp character("quot"), do: "\""
  defp character("apos"), do: "'"
  defp character("#x" <> hex), do: hex |> Integer.parse(16) |> character_at()
  defp character("#" <> number), do: number |> Integer.parse() |> character_at()
  defp character(_), do: malformed()

  defp character_at({code, ""}) when code in 1..0xD7FF or code in 0xE000..0x10FFFF,
    do: <<code::utf8>>

  defp character_at(_), do: malformed()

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

  # Descendants by one name or more, in document order. Those inside of one that was
  # found are not looked for.
  def find(nil, _names), do: []

  def find({_, _, nodes}, names) do
    names = List.wrap(names)

    Enum.flat_map(nodes, fn
      {name, _, _} = node -> if name in names, do: [node], else: find(node, names)
      _ -> []
    end)
  end

  def text_of(nil), do: ""
  def text_of(text) when is_binary(text), do: text
  def text_of({_, _, nodes}), do: Enum.map_join(nodes, &text_of/1)
end
