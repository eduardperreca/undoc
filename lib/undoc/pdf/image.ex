defmodule Undoc.Pdf.Image do
  @moduledoc false
  # Image objects as files: JPEG data is one already, fax data is put in a TIFF, and
  # pixels in a PNG. Those that would need their pixels converted (CMYK, spot
  # colours) or another decoder (JBIG2, JPEG 2000, LZW) give nil.

  # `get` resolves references, `decode` gives the bytes of a stream.
  def load({:stream, dict, data}, get, decode) do
    dict = Map.new(dict, fn {key, value} -> {key, get.(value)} end)
    filters = for filter <- List.wrap(dict["Filter"]), do: get.(filter)

    case Enum.split(filters, -1) do
      {before, [{:name, name}]} when name in ["DCTDecode", "DCT"] ->
        decode.({:stream, %{"Filter" => before}, data})

      {before, [{:name, name}]} when name in ["CCITTFaxDecode", "CCF"] ->
        fax = decode.({:stream, %{"Filter" => before}, data})
        params = params(dict, get)
        tiff(fax, dict["Width"], dict["Height"], params, range(dict, get) == [1, 0])

      _ ->
        with {bits, type, channels, palette} <- color(dict, is_function(data), get, decode),
             width when is_integer(width) and width > 0 <- dict["Width"],
             height when is_integer(height) and height > 0 <- dict["Height"],
             size = div(width * channels * bits + 7, 8),
             filter when filter != nil <- row_filter(dict, {channels, bits, width}, get) do
          {:stream, %{"Filter" => filters}, data}
          |> decode.()
          |> png(size, filter, {width, height, bits, type}, palette)
        else
          _ -> nil
        end
    end
  end

  # {bits per channel, PNG colour type, channels, palette}
  defp color(%{"ImageMask" => true} = dict, _encrypted?, get, _decode),
    do: color(:gray, 1, range(dict, get))

  defp color(%{"BitsPerComponent" => bits} = dict, encrypted?, get, decode)
       when bits in [1, 2, 4, 8, 16] do
    range = range(dict, get)

    case space(dict["ColorSpace"], get) do
      {:indexed, base, lookup} when bits <= 8 ->
        plain? = range == [] or range == [0, 2 ** bits - 1]
        palette = if plain?, do: palette(base, lookup, encrypted?, decode)
        palette && {bits, 3, 1, fit(palette, 3 * 2 ** bits)}

      space ->
        color(space, bits, range)
    end
  end

  defp color(_dict, _encrypted?, _get, _decode), do: nil

  defp color(:gray, bits, []), do: {bits, 0, 1, ""}
  defp color(:gray, bits, [from, to]) when from == 0 and to == 1, do: {bits, 0, 1, ""}

  defp color(:gray, bits, [from, to]) when from == 1 and to == 0 and bits <= 8,
    do: {bits, 3, 1, negative(bits)}

  defp color(:rgb, bits, range) when bits >= 8 and (range == [] or range == [0, 1, 0, 1, 0, 1]),
    do: {bits, 2, 3, ""}

  defp color(_space, _bits, _range), do: nil

  # What the least and the most of each channel stand for.
  defp range(dict, get), do: dict["Decode"] |> List.wrap() |> Enum.map(get)

  defp space({:name, name}, _get) when name in ["DeviceGray", "CalGray", "G"], do: :gray
  defp space({:name, name}, _get) when name in ["DeviceRGB", "CalRGB", "RGB"], do: :rgb

  defp space([kind | rest], get) do
    case {get.(kind), rest} do
      {{:name, "ICCBased"}, [profile | _]} ->
        with {:stream, dict, _} <- get.(profile), do: %{1 => :gray, 3 => :rgb}[get.(dict["N"])]

      {{:name, "Indexed"}, [base, _last, lookup]} ->
        base = get.(base)
        # One based on another isn't allowed, and could go round in a loop.
        nested? = is_list(base) and get.(List.first(base)) == {:name, "Indexed"}
        {:indexed, if(not nested?, do: space(base, get)), get.(lookup)}

      {{:name, _} = name, _} ->
        space(name, get)

      _ ->
        nil
    end
  end

  defp space(_other, _get), do: nil

  # The strings of an encrypted file are not decrypted, so their colours are wrong.
  defp palette(_base, {:string, _}, true, _decode), do: nil
  defp palette(base, {:string, bytes}, _, _decode), do: rgb(base, bytes)
  defp palette(base, {:stream, _, _} = stream, _, decode), do: rgb(base, decode.(stream))
  defp palette(_base, _lookup, _, _decode), do: nil

  defp rgb(:rgb, bytes), do: bytes
  defp rgb(:gray, bytes), do: for(<<gray <- bytes>>, into: "", do: <<gray, gray, gray>>)
  defp rgb(_, _), do: nil

  # Black and white the other way round: 0 is white.
  defp negative(bits) do
    last = 2 ** bits - 1
    rgb(:gray, for(n <- last..0//-1, into: "", do: <<div(n * 255, last)>>))
  end

  defp fit(bytes, size) when byte_size(bytes) >= size, do: binary_part(bytes, 0, size)
  defp fit(bytes, size), do: bytes <> <<0::size((size - byte_size(bytes)) * 8)>>

  # The parameters of the last filter.
  defp params(dict, get) do
    params = with list when is_list(list) <- dict["DecodeParms"], do: get.(List.last(list))
    params = if is_map(params), do: params, else: %{}
    Map.new(params, fn {name, value} -> {name, get.(value)} end)
  end

  # Faxes and black and white scans. TIFF holds the same data, if rows don't start
  # on a new byte, and if those of the older kind have a mark between them.
  defp tiff(data, width, height, params, negative?)
       when is_integer(width) and is_integer(height) do
    k = Map.get(params, "K", 0)

    if fits_tiff?(data, width, k, params) do
      # Which of the two is black, after what the filter and the image say.
      inverted? = params["BlackIs1"] == true != negative?

      # {tag, type, value}, where type 3 has 16 bits and 4 has 32.
      tags =
        [
          {256, 4, width},
          {257, 4, height},
          {258, 3, 1},
          {259, 3, if(k < 0, do: 4, else: 3)},
          {262, 3, if(inverted?, do: 1, else: 0)},
          {273, 4, 8},
          {277, 3, 1},
          {278, 4, height},
          {279, 4, byte_size(data)}
        ] ++ if(k < 0, do: [], else: [{292, 4, min(k, 1)}])

      # The list of tags has to start at an even byte.
      data = if rem(byte_size(data), 2) == 1, do: data <> <<0>>, else: data

      # In this byte order a small number is the same in both types.
      entries =
        for {tag, type, value} <- tags,
            into: "",
            do: <<tag::little-16, type::little-16, 1::little-32, value::little-32>>

      <<"II*", 0, 8 + byte_size(data)::little-32, data::binary, length(tags)::little-16,
        entries::binary, 0::32>>
    end
  end

  defp tiff(_data, _width, _height, _params, _negative?), do: nil

  defp fits_tiff?(data, width, k, params) do
    data != "" and Map.get(params, "Columns", 1728) == width and
      params["EncodedByteAlign"] != true and (k < 0 or match?(<<0::11, _::bitstring>>, data))
  end

  # A PNG has a byte before each row that says how it is filtered. PDFs borrow the
  # same filters, so rows are copied as they are: `:kept` if they have that byte.
  defp row_filter(dict, {channels, bits, width}, get) do
    params = params(dict, get)
    param = &Map.get(params, &1, &2)

    predictor = param.("Predictor", 1)
    layout = {param.("Colors", 1), param.("BitsPerComponent", 8), param.("Columns", 1)}

    cond do
      predictor == 1 -> 0
      layout != {channels, bits, width} -> nil
      # The TIFF one is the filter that PNG calls "Sub", if a channel is a byte.
      predictor == 2 and bits == 8 -> 1
      predictor in 10..15 -> :kept
      true -> nil
    end
  end

  # Data cut short gives an image with fewer rows.
  defp png(pixels, size, filter, {width, height, bits, type}, palette) do
    size = if filter == :kept, do: size + 1, else: size
    height = min(height, div(byte_size(pixels), size))

    if height > 0 do
      rows = pixels |> binary_part(0, height * size) |> filtered(size, filter)

      IO.iodata_to_binary([
        <<0x89, "PNG\r\n", 0x1A, "\n">>,
        chunk("IHDR", <<width::32, height::32, bits, type, 0, 0, 0>>),
        if(palette == "", do: "", else: chunk("PLTE", palette)),
        chunk("IDAT", :zlib.compress(rows)),
        chunk("IEND", "")
      ])
    end
  end

  defp filtered(rows, _size, :kept), do: rows

  defp filtered(rows, size, filter),
    do: for(<<row::binary-size(^size) <- rows>>, into: "", do: <<filter, row::binary>>)

  defp chunk(type, data),
    do: [<<byte_size(data)::32>>, type, data, <<:erlang.crc32([type, data])::32>>]
end
