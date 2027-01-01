defmodule Undoc.Pdf.Parser do
  @moduledoc false
  # PDF syntax. Values map to Elixir terms: numbers, lists, maps with string
  # keys, `{:name, "X"}`, `{:string, bytes}`, `{:ref, number}`, `{:op, "Tj"}`,
  # and `{:stream, dict, bytes}` for objects that carry a stream.

  alias Undoc.{Budget, Zip}
  alias Undoc.Pdf.{Crypt, Lzw, Predictor}

  @space [0, 9, 10, 12, 13, 32]
  @delimiters ~c"()<>[]{}/%"

  # Reads every object by scanning the file, without the cross-reference
  # table: this also opens files whose table is broken. Where an object is
  # defined twice the last one wins, which is how PDF updates work. Gives the
  # objects and the trailers.
  def objects(binary, budget, password \\ nil) do
    {found, _end} =
      ~r/(?<![0-9])(\d{1,10})[\s\0]+(\d{1,5})[\s\0]+obj/
      |> Regex.scan(binary, return: :index)
      |> Enum.reduce({[], 0}, fn [{at, length}, number, generation], {found, skip_to} ->
        # What looks like an object inside a stream is only data.
        if at < skip_to do
          {found, skip_to}
        else
          {object, stop} = object(binary, at + length)
          {[{integer(binary, number), integer(binary, generation), object} | found], stop}
        end
      end)

    found = Enum.reverse(found)

    trailers =
      trailers(binary) ++
        for {_, _, {:stream, %{"Type" => {:name, "XRef"}} = dict, _}} <- found, do: dict

    plain = Map.new(found, fn {number, _, object} -> {number, object} end)
    key = Crypt.key(trailers, &resolve(&1, plain), password)

    objects =
      Enum.reduce(found, %{}, fn {number, generation, object}, objects ->
        object = decrypt(object, key, number, generation)
        objects |> Map.put(number, object) |> unpack(object, budget)
      end)

    {objects, trailers}
  end

  defp integer(binary, {at, length}), do: binary |> binary_part(at, length) |> String.to_integer()

  # Some files leave it as it is, for programs that look for it.
  defp decrypt({:stream, %{"Type" => {:name, "Metadata"}} = dict, data}, key, number, generation)
       when key != nil do
    if :binary.match(data, "<rdf:RDF") == :nomatch,
      do: {:stream, dict, fn -> Crypt.decrypt(data, key, number, generation) end},
      else: {:stream, Map.delete(dict, "Filter"), data}
  end

  # Later, when the stream is read: most are images, which nobody reads.
  defp decrypt({:stream, dict, data}, key, number, generation) when key != nil,
    do: {:stream, dict, fn -> Crypt.decrypt(data, key, number, generation) end}

  # Such as the title of the file, and the address of a link.
  defp decrypt({:string, data}, key, number, generation) when key != nil,
    do: {:string, Crypt.decrypt(data, key, number, generation)}

  defp decrypt(%{} = dict, key, number, generation) when key != nil,
    do: Map.new(dict, fn {name, value} -> {name, decrypt(value, key, number, generation)} end)

  defp decrypt([_ | _] = list, key, number, generation) when key != nil,
    do: Enum.map(list, &decrypt(&1, key, number, generation))

  defp decrypt(object, _key, _number, _generation), do: object

  # `objects` is the map that objects/3 gives, or a table with the same.
  def resolve(value, objects, depth \\ 0)

  def resolve({:ref, number}, objects, depth) when depth < 32,
    do: number |> find(objects) |> resolve(objects, depth + 1)

  def resolve({:ref, _}, _objects, _depth), do: nil
  def resolve(value, _objects, _depth), do: value

  defp find(number, %{} = objects), do: objects[number]

  defp find(number, table) do
    case :ets.lookup(table, number) do
      [{_, object}] -> object
      [] -> nil
    end
  end

  defp trailers(binary) do
    {found, _end} =
      binary
      |> :binary.matches("trailer")
      |> Enum.reduce({[], 0}, fn {at, length}, {found, skip_to} ->
        # Not those inside of another, which would each be read to its end.
        if at < skip_to do
          {found, skip_to}
        else
          {value, rest} = value(from(binary, at + length))
          {[value | found], byte_size(binary) - byte_size(rest)}
        end
      end)

    found |> Enum.reverse() |> Enum.filter(&is_map/1)
  end

  defp object(binary, at) do
    {value, rest} = value(from(binary, at))
    rest = skip(rest)

    case {value, rest} do
      {%{} = dict, "stream" <> rest} ->
        data = after_eol(rest)
        start = byte_size(binary) - byte_size(data)
        size = stream_size(data, dict["Length"])
        {{:stream, dict, binary_part(binary, start, size)}, start + size}

      _ ->
        {value, byte_size(binary) - byte_size(rest)}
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
         data when byte_size(data) >= first <- decode(stream, budget, &resolve(&1, objects)) do
      size = byte_size(data) - first
      numbers = data |> binary_part(0, first) |> tokens() |> Enum.chunk_every(2, 2, :discard)
      places = for [number, at] <- numbers, is_integer(at) and at in 0..size, do: {number, at}
      starts = places |> Enum.map(&elem(&1, 1)) |> Enum.uniq() |> Enum.sort()

      # An object ends where the next one starts, so that no part is read twice.
      values =
        for {at, stop} <- Enum.zip(starts, Enum.drop(starts, 1) ++ [size]), into: %{} do
          {value, _} = data |> binary_part(first + at, stop - at) |> value()
          {at, value}
        end

      for {number, at} <- places, into: objects, do: {number, values[at]}
    else
      _ -> objects
    end
  end

  defp unpack(objects, _object, _budget), do: objects

  @predicted for name <- ~w(FlateDecode Fl LZWDecode LZW), do: {:name, name}

  # The bytes of a stream after its filters, or "" for filters that hold images.
  def decode({:stream, dict, data}, budget, get) do
    data = if is_function(data), do: data.(), else: data
    params = dict["DecodeParms"] |> get.() |> List.wrap() |> Stream.concat(Stream.cycle([nil]))

    case dict["Filter"] |> get.() |> List.wrap() do
      [] ->
        Budget.spend(budget, :read, byte_size(data))
        data

      filters ->
        # What goes in counts if it is more: a filter can give nothing in the end.
        filters
        |> Enum.zip(params)
        |> Enum.reduce(data, fn {filter, params}, data ->
          unpack_once(get.(filter), get.(params), data, budget, get)
        end)
    end
  end

  defp unpack_once(filter, params, data, budget, get) do
    out = filter(filter, data, Budget.left(budget))
    Budget.spend(budget, :read, max(byte_size(data), byte_size(out)))
    if filter in @predicted, do: Predictor.undo(out, params, get), else: out
  end

  defp filter({:name, name}, data, left) when name in ["FlateDecode", "Fl"],
    do: Zip.inflate(data, left)

  defp filter({:name, name}, data, _) when name in ["ASCII85Decode", "A85"], do: ascii85(data)

  defp filter({:name, name}, data, _) when name in ["ASCIIHexDecode", "AHx"],
    do: data |> hex([]) |> elem(0)

  defp filter({:name, name}, data, left) when name in ["LZWDecode", "LZW"],
    do: Lzw.decode(data, left)

  defp filter({:name, name}, data, _) when name in ["RunLengthDecode", "RL"], do: runs(data, [])
  defp filter(_, _, _), do: ""

  defp runs(<<n, bytes::binary-size(n + 1), rest::binary>>, acc) when n < 128,
    do: runs(rest, [acc, bytes])

  defp runs(<<n, byte, rest::binary>>, acc) when n > 128,
    do: runs(rest, [acc, :binary.copy(<<byte>>, 257 - n)])

  defp runs(_end, acc), do: IO.iodata_to_binary(acc)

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
  def tokens(binary), do: binary |> reduce([], &[&1 | &2]) |> Enum.reverse()

  # Without a list of them all: a drawing has hundreds of thousands.
  def reduce(binary, acc, fun) do
    case value(binary) do
      {:eof, _} -> acc
      # The bytes of an inline image are not tokens.
      {{:op, "ID"}, rest} -> rest |> after_image() |> reduce(acc, fun)
      {value, rest} -> reduce(rest, fun.(value, acc), fun)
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
      <<c, _::binary>> = rest when c in ?0..?9 -> integer(rest, 0, 1, rest)
      <<?-, c, _::binary>> = rest when c in ?0..?9 -> integer(from(rest, 1), 0, -1, rest)
      # Files made to be read aloud have lists with millions of them.
      <<"null", c, _::binary>> = rest when c in @space -> {nil, from(rest, 4)}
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

  # Most of a page is numbers, so the usual ones have a short way. `whole` is
  # where the number began, to start over the long way.
  defp integer(<<c, rest::binary>>, n, sign, whole)
       when c in ?0..?9 and n < 1_000_000_000_000_000,
       do: integer(rest, n * 10 + c - ?0, sign, whole)

  defp integer("." <> rest, n, sign, whole), do: fraction(rest, n, 1, sign, whole)

  defp integer(rest, n, sign, whole) do
    cond do
      not ended?(rest) -> whole |> word() |> atom()
      sign == 1 -> reference(n, rest)
      true -> {-n, rest}
    end
  end

  defp fraction(<<c, rest::binary>>, n, scale, sign, whole)
       when c in ?0..?9 and scale < 1_000_000_000_000,
       do: fraction(rest, n * 10 + c - ?0, scale * 10, sign, whole)

  defp fraction(rest, n, scale, sign, whole),
    do: if(ended?(rest), do: {sign * n / scale, rest}, else: whole |> word() |> atom())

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
    with <<c, _::binary>> when c in @space <- rest,
         <<c, _::binary>> = generation when c in ?0..?9 <- skip(rest),
         <<c, _::binary>> = after_digits when c in @space <- digits(generation),
         "R" <> after_ref <- skip(after_digits),
         true <- ended?(after_ref) do
      {{:ref, n}, after_ref}
    else
      _ -> {n, rest}
    end
  end

  defp digits(<<c, rest::binary>>) when c in ?0..?9, do: digits(rest)
  defp digits(rest), do: rest

  defp ended?(<<c, _::binary>>), do: c in @space or c in @delimiters
  defp ended?(""), do: true

  # Reading a number takes the square of its length.
  @max_number 100

  # PDF allows "5.", ".5" and "+5", which Elixir's parsers don't.
  defp number(word) when byte_size(word) > @max_number, do: nil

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

  defp word(binary) do
    size = word_size(binary, 0)
    {binary_part(binary, 0, size), from(binary, size)}
  end

  defp word_size(<<c, rest::binary>>, size) when c not in @space and c not in @delimiters,
    do: word_size(rest, size + 1)

  defp word_size(_rest, size), do: size

  defp unescape(name) do
    if String.contains?(name, "#"),
      do:
        Regex.replace(~r/#([0-9a-fA-F]{2})/, name, fn _, hex -> <<String.to_integer(hex, 16)>> end),
      else: name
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
