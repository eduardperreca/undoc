defmodule Undoc.Pdf.Parser do
  @moduledoc false
  # PDF syntax. Values map to Elixir terms: numbers, lists, maps with string
  # keys, `{:name, "X"}`, `{:string, bytes}`, `{:ref, number}`, `{:op, "Tj"}`,
  # and `{:stream, dict, bytes}` for objects that carry a stream.

  alias Undoc.Zip

  @space [0, 9, 10, 12, 13, 32]
  @delimiters ~c"()<>[]{}/%"

  # Reads every object by scanning the file, without the cross-reference
  # table: this also opens files whose table is broken. Where an object is
  # defined twice the last one wins, which is how PDF updates work.
  def objects(binary, budget) do
    {objects, _end} =
      ~r/(?<![0-9])(\d{1,10})[\s\0]+\d{1,5}[\s\0]+obj/
      |> Regex.scan(binary, return: :index)
      |> Enum.reduce({%{}, 0}, fn [{at, length}, {n_at, n_length}], {objects, skip_to} ->
        # What looks like an object inside a stream is only data.
        if at < skip_to do
          {objects, skip_to}
        else
          number = binary |> binary_part(n_at, n_length) |> String.to_integer()
          {object, stop} = object(binary, at + length)
          {objects |> Map.put(number, object) |> unpack(object, budget), stop}
        end
      end)

    objects
  end

  def trailers(binary) do
    for {at, length} <- :binary.matches(binary, "trailer"),
        {%{} = dict, _} <- [value(from(binary, at + length))],
        do: dict
  end

  defp object(binary, at) do
    {value, rest} = value(from(binary, at))
    stop = byte_size(binary) - byte_size(rest)

    case {value, skip(rest)} do
      {%{} = dict, "stream" <> rest} ->
        data = after_eol(rest)
        start = byte_size(binary) - byte_size(data)
        size = stream_size(data, dict["Length"])
        {{:stream, dict, binary_part(binary, start, size)}, start + size}

      _ ->
        {value, stop}
    end
  end

  defp after_eol("\r\n" <> rest), do: rest
  defp after_eol(<<c, rest::binary>>) when c in ~c"\r\n", do: rest
  defp after_eol(rest), do: rest

  # /Length may be missing, wrong, or a reference to an object not read yet.
  defp stream_size(data, length) do
    trusted? =
      is_integer(length) and length >= 0 and length <= byte_size(data) and
        match?("endstream" <> _, skip(from(data, length)))

    with false <- trusted?, {at, _} <- :binary.match(data, "endstream") do
      at
    else
      true -> length
      :nomatch -> byte_size(data)
    end
  end

  # Object streams: many small objects compressed together.
  defp unpack(objects, {:stream, %{"Type" => {:name, "ObjStm"}} = dict, _} = stream, budget) do
    with %{"N" => count, "First" => first} when is_integer(count) and is_integer(first) <- dict,
         data when byte_size(data) >= first <- decode(stream, budget) do
      data
      |> binary_part(0, first)
      |> tokens()
      |> Enum.chunk_every(2, 2, :discard)
      |> Enum.reduce(objects, fn
        [number, offset], objects when is_integer(offset) and first + offset <= byte_size(data) ->
          Map.put(objects, number, data |> from(first + offset) |> value() |> elem(0))

        _, objects ->
          objects
      end)
    else
      _ -> objects
    end
  end

  defp unpack(objects, _object, _budget), do: objects

  # The bytes that all the streams of a document may still expand to. A stream
  # counts each time it is read: forms that draw each other can repeat it
  # millions of times.
  def budget(max_size) do
    budget = :counters.new(1, [])
    :counters.put(budget, 1, max_size)
    budget
  end

  # The bytes of a stream after its filters, or "" for filters that hold images.
  def decode({:stream, dict, data}, budget) do
    left = :counters.get(budget, 1)
    data = dict["Filter"] |> List.wrap() |> Enum.reduce(data, &filter(&1, &2, left))
    if byte_size(data) > left, do: raise(Undoc.Error, reason: :too_large)
    :counters.sub(budget, 1, byte_size(data))
    data
  end

  defp filter({:name, name}, data, left) when name in ["FlateDecode", "Fl"],
    do: Zip.inflate(data, left)

  defp filter({:name, name}, data, _) when name in ["ASCII85Decode", "A85"], do: ascii85(data)

  defp filter({:name, name}, data, _) when name in ["ASCIIHexDecode", "AHx"],
    do: data |> hex([]) |> elem(0)

  defp filter(_, _, _), do: ""

  defp ascii85(data), do: ascii85(data, [], [])

  defp ascii85(<<c, rest::binary>>, group, acc) when c in @space, do: ascii85(rest, group, acc)
  defp ascii85("z" <> rest, [], acc), do: ascii85(rest, [], [acc, <<0::32>>])

  defp ascii85(<<c, rest::binary>>, group, acc) when c in ?!..?u do
    case [c - ?! | group] do
      [_, _, _, _, _] = full -> ascii85(rest, [], [acc, <<base85(full)::32>>])
      group -> ascii85(rest, group, acc)
    end
  end

  defp ascii85(_end, group, acc) when length(group) < 2, do: IO.iodata_to_binary(acc)

  defp ascii85(_end, group, acc) do
    missing = 5 - length(group)
    bytes = binary_part(<<base85(List.duplicate(84, missing) ++ group)::32>>, 0, 4 - missing)
    IO.iodata_to_binary([acc, bytes])
  end

  defp base85(reversed), do: List.foldr(reversed, 0, &(&2 * 85 + &1))

  # Every value in a content stream, CMap or object stream header.
  def tokens(binary), do: tokens(binary, [])

  defp tokens(binary, acc) do
    case value(binary) do
      {:eof, _} -> Enum.reverse(acc)
      # The bytes of an inline image are not tokens.
      {{:op, "ID"}, rest} -> tokens(after_image(rest), acc)
      {value, rest} -> tokens(rest, [value | acc])
    end
  end

  defp after_image(data) do
    case Regex.run(~r/\sEI(?=\s|\z)/, data, return: :index) do
      [{at, length}] -> from(data, at + length)
      nil -> ""
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def value(binary) do
    case skip(binary) do
      "" -> {:eof, ""}
      "<<" <> rest -> dict(rest, [])
      "<" <> rest -> with {bytes, rest} <- hex(rest, []), do: {{:string, bytes}, rest}
      "(" <> rest -> string(rest, 0, [])
      "[" <> rest -> list(rest, [])
      "/" <> rest -> with {name, rest} <- word(rest), do: {{:name, unescape(name)}, rest}
      ">>" <> rest -> {:end_dict, rest}
      "]" <> rest -> {:end_list, rest}
      <<c, rest::binary>> when c in @delimiters -> {{:op, <<c>>}, rest}
      rest -> rest |> word() |> atom()
    end
  end

  defp list(binary, acc) do
    case value(binary) do
      {stop, rest} when stop in [:end_list, :eof] -> {Enum.reverse(acc), rest}
      {value, rest} -> list(rest, [value | acc])
    end
  end

  defp dict(binary, acc) do
    case value(binary) do
      {stop, rest} when stop in [:end_dict, :eof] -> {Map.new(acc), rest}
      {{:name, key}, rest} -> dict_value(key, rest, acc)
      {_junk, rest} -> dict(rest, acc)
    end
  end

  defp dict_value(key, binary, acc) do
    case value(binary) do
      {stop, rest} when stop in [:end_dict, :eof] -> {Map.new(acc), rest}
      {value, rest} -> dict(rest, [{key, value} | acc])
    end
  end

  defp atom({"true", rest}), do: {true, rest}
  defp atom({"false", rest}), do: {false, rest}
  defp atom({"null", rest}), do: {nil, rest}

  defp atom({<<c, _::binary>> = word, rest}) when c in ?0..?9 or c in ~c"+-." do
    case number(word) do
      n when is_integer(n) and n >= 0 -> reference(n, rest)
      nil -> {{:op, word}, rest}
      n -> {n, rest}
    end
  end

  defp atom({word, rest}), do: {{:op, word}, rest}

  defp reference(n, rest) do
    case Regex.run(~r/\A[\s\0]+\d{1,5}[\s\0]+R(?![^\s\0()<>\[\]{}\/%])/, rest) do
      [match] -> {{:ref, n}, from(rest, byte_size(match))}
      nil -> {n, rest}
    end
  end

  # PDF allows "5.", ".5" and "+5", which Elixir's parsers don't.
  defp number(word) do
    {sign, digits} =
      case word do
        "-" <> digits -> {-1, digits}
        "+" <> digits -> {1, digits}
        digits -> {1, digits}
      end

    case Integer.parse(digits) do
      {n, ""} ->
        sign * n

      _ ->
        case Float.parse("0" <> digits) do
          {n, rest} when rest in ["", "."] -> sign * n
          _ -> nil
        end
    end
  end

  defp word(binary), do: word(binary, 0)

  defp word(binary, size) do
    case binary do
      <<_::binary-size(^size), c, _::binary>> when c not in @space and c not in @delimiters ->
        word(binary, size + 1)

      <<word::binary-size(^size), rest::binary>> ->
        {word, rest}
    end
  end

  defp unescape(name) do
    Regex.replace(~r/#([0-9a-fA-F]{2})/, name, fn _, hex -> <<String.to_integer(hex, 16)>> end)
  end

  defp hex(<<c, rest::binary>>, acc) when c in ?0..?9, do: hex(rest, [c - ?0 | acc])
  defp hex(<<c, rest::binary>>, acc) when c in ?a..?f, do: hex(rest, [c - ?a + 10 | acc])
  defp hex(<<c, rest::binary>>, acc) when c in ?A..?F, do: hex(rest, [c - ?A + 10 | acc])
  defp hex(<<c, rest::binary>>, acc) when c != ?>, do: hex(rest, acc)

  defp hex(rest, acc) do
    acc = if rem(length(acc), 2) == 1, do: [0 | acc], else: acc
    rest = if rest == "", do: "", else: from(rest, 1)
    {for(digit <- Enum.reverse(acc), into: <<>>, do: <<digit::4>>), rest}
  end

  defp string("", _depth, acc), do: {{:string, IO.iodata_to_binary(acc)}, ""}
  defp string(")" <> rest, 0, acc), do: {{:string, IO.iodata_to_binary(acc)}, rest}
  defp string(")" <> rest, depth, acc), do: string(rest, depth - 1, [acc, ")"])
  defp string("(" <> rest, depth, acc), do: string(rest, depth + 1, [acc, "("])
  defp string("\\\r\n" <> rest, depth, acc), do: string(rest, depth, acc)

  defp string(<<"\\", c, rest::binary>>, depth, acc) when c in ~c"\r\n",
    do: string(rest, depth, acc)

  defp string(<<"\\", c, _::binary>> = binary, depth, acc) when c in ?0..?7 do
    [match, digits] = Regex.run(~r/\A\\([0-7]{1,3})/, binary)
    byte = digits |> String.to_integer(8) |> Bitwise.band(255)
    string(from(binary, byte_size(match)), depth, [acc, byte])
  end

  defp string(<<"\\", c, rest::binary>>, depth, acc) do
    byte =
      case c do
        ?n -> ?\n
        ?r -> ?\r
        ?t -> ?\t
        ?b -> ?\b
        ?f -> ?\f
        c -> c
      end

    string(rest, depth, [acc, byte])
  end

  defp string(<<c, rest::binary>>, depth, acc), do: string(rest, depth, [acc, c])

  defp skip(<<c, rest::binary>>) when c in @space, do: skip(rest)
  defp skip("%" <> rest), do: rest |> skip_comment() |> skip()
  defp skip(rest), do: rest

  defp skip_comment(<<c, rest::binary>>) when c not in ~c"\r\n", do: skip_comment(rest)
  defp skip_comment(rest), do: rest

  defp from(binary, at), do: binary_part(binary, at, byte_size(binary) - at)
end
