defmodule Undoc.Pdf.Cff do
  @moduledoc false
  # Reads from a CFF font file which glyph name each code draws. This is where
  # compressed LaTeX files keep it. The outlines are not read.

  import Bitwise

  # The names every CFF font has without storing them, up to number 228. The
  # rest are small capitals and fractions of expert fonts, but for the ligatures.
  @standard ~w(.notdef space exclam quotedbl numbersign dollar percent ampersand quoteright
               parenleft parenright asterisk plus comma hyphen period slash zero one two three four
               five six seven eight nine colon semicolon less equal greater question at) ++
              Enum.map(?A..?Z, &<<&1>>) ++
              ~w(bracketleft backslash bracketright asciicircum underscore quoteleft) ++
              Enum.map(?a..?z, &<<&1>>) ++
              ~w(braceleft bar braceright asciitilde exclamdown cent sterling fraction yen florin
                 section currency quotesingle quotedblleft guillemotleft guilsinglleft
                 guilsinglright fi fl endash dagger daggerdbl periodcentered paragraph bullet
                 quotesinglbase quotedblbase quotedblright guillemotright ellipsis perthousand
                 questiondown grave acute circumflex tilde macron breve dotaccent dieresis ring
                 cedilla hungarumlaut ogonek caron emdash AE ordfeminine Lslash Oslash OE
                 ordmasculine ae dotlessi lslash oslash oe germandbls onesuperior logicalnot mu
                 trademark Eth onehalf plusminus Thorn onequarter divide brokenbar degree thorn
                 threequarters twosuperior registered minus eth multiply threesuperior copyright
                 Aacute Acircumflex Adieresis Agrave Aring Atilde Ccedilla Eacute Ecircumflex
                 Edieresis Egrave Iacute Icircumflex Idieresis Igrave Ntilde Oacute Ocircumflex
                 Odieresis Ograve Otilde Scaron Uacute Ucircumflex Udieresis Ugrave Yacute
                 Ydieresis Zcaron aacute acircumflex adieresis agrave aring atilde ccedilla eacute
                 ecircumflex edieresis egrave iacute icircumflex idieresis igrave ntilde oacute
                 ocircumflex odieresis ograve otilde scaron uacute ucircumflex udieresis ugrave
                 yacute ydieresis zcaron)
  @names @standard
         |> Enum.with_index()
         |> Map.new(fn {name, i} -> {i, name} end)
         |> Map.merge(%{266 => "ff", 267 => "ffi", 268 => "ffl"})
  @stored_from 391

  # `[{code, glyph name}]`, or nil when the font uses a standard encoding or
  # can't be read.
  def encoding(<<_major, _minor, header, _, _::binary>> = file) do
    {_names, rest} = file |> from(header) |> index()
    {[top | _], rest} = index(rest)
    {strings, _} = index(rest)
    top = dict(top, [], %{})

    with offset when is_integer(offset) and offset > 1 <- top[16],
         glyphs when is_integer(glyphs) <- top[17] do
      <<count::16, _::binary>> = from(file, glyphs)
      strings = strings |> Enum.with_index(@stored_from) |> Map.new(fn {s, i} -> {i, s} end)
      names = Map.merge(@names, strings)
      sids = charset(file, top[15] || 0, count - 1)

      for {code, sid} <- codes(from(file, offset), sids),
          name = names[sid],
          do: {code, name}
    else
      _ -> nil
    end
  rescue
    # A font that is cut or damaged only loses its own encoding.
    _ in [MatchError, FunctionClauseError, ArgumentError, CaseClauseError] -> nil
  end

  def encoding(_), do: nil

  # A list of byte strings: their count, the size of an offset, the offsets.
  defp index(<<0::16, rest::binary>>), do: {[], rest}

  defp index(<<count::16, size, rest::binary>>) do
    bits = size * 8
    table = binary_part(rest, 0, (count + 1) * size)
    offsets = for <<offset::size(^bits) <- table>>, do: offset
    data = from(rest, (count + 1) * size)

    items =
      for [a, b] <- Enum.chunk_every(offsets, 2, 1, :discard),
          do: binary_part(data, a - 1, b - a)

    {items, from(data, List.last(offsets) - 1)}
  end

  # Numbers come before the operator they belong to. Only the last is kept.
  defp dict(<<12, op, rest::binary>>, args, acc), do: dict(rest, [], put(acc, {12, op}, args))
  defp dict(<<op, rest::binary>>, args, acc) when op <= 21, do: dict(rest, [], put(acc, op, args))
  defp dict(<<28, n::signed-16, rest::binary>>, args, acc), do: dict(rest, [n | args], acc)
  defp dict(<<29, n::signed-32, rest::binary>>, args, acc), do: dict(rest, [n | args], acc)
  defp dict(<<30, rest::binary>>, args, acc), do: rest |> after_real() |> dict([nil | args], acc)

  defp dict(<<b, rest::binary>>, args, acc) when b in 32..246,
    do: dict(rest, [b - 139 | args], acc)

  defp dict(<<b, c, rest::binary>>, args, acc) when b in 247..250,
    do: dict(rest, [(b - 247) * 256 + c + 108 | args], acc)

  defp dict(<<b, c, rest::binary>>, args, acc) when b in 251..254,
    do: dict(rest, [-(b - 251) * 256 - c - 108 | args], acc)

  defp dict(_end, _args, acc), do: acc

  defp put(acc, op, args), do: Map.put(acc, op, List.first(args))

  defp after_real(<<a::4, b::4, rest::binary>>),
    do: if(a == 15 or b == 15, do: rest, else: after_real(rest))

  # The name number of every glyph after the first.
  defp charset(_file, offset, count) when offset <= 2, do: Enum.take(1..228, count)

  defp charset(file, offset, count) do
    case from(file, offset) do
      <<0, rest::binary>> ->
        for <<sid::16 <- binary_part(rest, 0, count * 2)>>, do: sid

      <<1, rest::binary>> ->
        rest |> ranges(8, count, []) |> Enum.take(count)

      <<2, rest::binary>> ->
        rest |> ranges(16, count, []) |> Enum.take(count)
    end
  end

  defp ranges(_rest, _bits, left, acc) when left <= 0, do: acc |> Enum.reverse() |> Enum.concat()

  defp ranges(rest, bits, left, acc) do
    <<first::16, more::size(^bits), rest::binary>> = rest
    ranges(rest, bits, left - more - 1, [Enum.to_list(first..(first + more)) | acc])
  end

  defp codes(<<format, count, rest::binary>>, sids) do
    {codes, rest} =
      case format &&& 0x7F do
        0 ->
          {:binary.bin_to_list(rest, 0, count), from(rest, count)}

        1 ->
          ranges = for <<first, more <- binary_part(rest, 0, count * 2)>>, do: {first, more}

          codes =
            Enum.flat_map(ranges, fn {first, more} -> Enum.to_list(first..(first + more)) end)

          {codes, from(rest, count * 2)}
      end

    extra =
      if format >= 0x80 do
        <<count, rest::binary>> = rest
        for <<code, sid::16 <- binary_part(rest, 0, count * 3)>>, do: {code, sid}
      else
        []
      end

    Enum.zip(codes, sids) ++ extra
  end

  defp from(binary, at), do: binary_part(binary, at, byte_size(binary) - at)
end
