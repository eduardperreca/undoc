defmodule Undoc.ImagesTest do
  use ExUnit.Case, async: true

  # Enough of a file to be recognised.
  @png <<0x89, "PNG\r\n", 0x1A, "\n", "pixels">>
  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0, "photo">>

  # Answers with `text`, and sends the images to the test.
  defp ask(text \\ "seen") do
    test = self()

    fn image ->
      send(test, {:image, image})
      text
    end
  end

  defp asked do
    receive do
      {:image, image} -> [image | asked()]
    after
      0 -> []
    end
  end

  defp zip(files) do
    {:ok, {_, binary}} =
      :zip.create(~c"t.zip", for({n, c} <- files, do: {to_charlist(n), c}), [:memory])

    binary
  end

  defp docx(images, targets) do
    drawings =
      for i <- images,
          into: "",
          do:
            ~s(<w:p><w:r><w:drawing><docPr descr="alt"/><blip r:embed="r#{i}"/></w:drawing></w:r></w:p>)

    rels =
      for {{target, _}, i} <- Enum.with_index(targets, 1),
          into: "",
          do: ~s(<Relationship Id="r#{i}" Type="a/image" Target="#{target}"/>)

    zip(
      [
        {"word/document.xml",
         ~s(<w:document xmlns:w="w" xmlns:r="r"><w:body>#{drawings}</w:body></w:document>)},
        {"word/_rels/document.xml.rels", "<Relationships>#{rels}</Relationships>"}
      ] ++ for({target, data} <- targets, data, do: {"word/" <> target, data})
    )
  end

  # A PDF with one page for each content, and `images` as {dictionary, data}.
  defp pdf(contents, images) do
    names = for i <- 1..length(images), into: "", do: "/I#{i} #{100 + i} 0 R "
    kids = for i <- 1..length(contents), into: "", do: "#{10 + i} 0 R "

    stream = fn dict, data ->
      "<< #{dict} /Length #{byte_size(data)} >> stream\n#{data}\nendstream"
    end

    objects =
      [
        {1, "<< /Type /Catalog /Pages 2 0 R >>"},
        {2,
         "<< /Kids [#{kids}] /MediaBox [0 0 600 800] /Resources << /XObject << #{names} >> " <>
           "/Font << /F1 << /Subtype /Type1 /BaseFont /Helvetica >> >> >> >>"}
      ] ++
        for({_, i} <- Enum.with_index(contents, 1), do: {10 + i, "<< /Contents #{50 + i} 0 R >>"}) ++
        for({content, i} <- Enum.with_index(contents, 1), do: {50 + i, stream.("", content)}) ++
        for {{dict, data}, i} <- Enum.with_index(images, 1),
            do: {100 + i, stream.("/Subtype /Image " <> dict, data)}

    body = for {n, object} <- objects, do: ["#{n} 0 obj\n", object, "\nendobj\n"]
    IO.iodata_to_binary(["%PDF-1.4\n", body, "trailer << /Root 1 0 R >>"])
  end

  @page "q 600 0 0 800 0 0 cm /I1 Do Q"
  @photo {"/Filter /DCTDecode", @jpeg}

  # The header, the palette and the rows of a PNG, whose checksums must be right.
  defp png(<<0x89, "PNG\r\n", 0x1A, "\n", chunks::binary>>) do
    chunks = chunks |> chunks() |> Map.new()
    assert chunks["IEND"] == ""
    {chunks["IHDR"], chunks["PLTE"], :zlib.uncompress(chunks["IDAT"])}
  end

  defp chunks(""), do: []

  defp chunks(<<size::32, type::binary-4, data::binary-size(size), crc::32, rest::binary>>) do
    assert crc == :erlang.crc32(type <> data)
    [{type, data} | chunks(rest)]
  end

  defp png_of(dict, data) do
    Undoc.convert(pdf([@page], [{dict <> " /Width 2 /Height 2", data}]), images: ask())

    case asked() do
      [%{media_type: "image/png", data: data}] -> png(data)
      [] -> nil
    end
  end

  describe "office files" do
    test "docx: the text goes after the image, which is asked for once" do
      binary = docx([1, 1], [{"media/a.jpg", @png}])

      assert Undoc.convert!(binary, images: ask(" a *cat*\n\n* one\n  * two\n")) ==
               String.duplicate("![alt](a.jpg)\n\na *cat*\n\n* one\n  * two\n\n", 2)
               |> String.trim()

      # The type comes from the bytes, not from the name.
      assert asked() == [%{data: @png, media_type: "image/png"}]
    end

    test "without a text, the output is that of no option" do
      binary = docx([1], [{"media/a.png", @png}])

      for answer <- [nil, "", " \n"],
          do: assert(Undoc.convert(binary, images: ask(answer)) == Undoc.convert(binary))
    end

    test "drawings, missing files and other data are not asked for" do
      targets = [
        {"media/a.emf", <<1, 0, 0, 0>>},
        {"media/a.svg", "<svg/>"},
        {"media/none.png", nil}
      ]

      binary = docx([1, 2, 3], targets)
      assert Undoc.convert(binary, images: ask()) == Undoc.convert(binary)
      assert asked() == []
    end

    test "pptx" do
      {:ok, pages} =
        Undoc.convert_pages(File.read!("test/fixtures/test.pptx"), images: ask("a chart"))

      assert Enum.any?(pages, &(&1 =~ "](image2.jpg)\n\na chart"))
      assert [%{media_type: "image/" <> _} | _] = asked()
    end

    test "epub: addresses are relative to the chapter" do
      binary =
        zip([
          {"META-INF/container.xml",
           ~s(<container><rootfile full-path="OPS/book.opf"/></container>)},
          {"OPS/book.opf",
           ~s(<package><item id="c" href="text/c.html"/><itemref idref="c"/></package>)},
          {"OPS/text/c.html",
           ~s(<html><body><p>A <img src="../img/my%20cat.png"> <img src="100%.png"></p></body></html>)},
          {"OPS/img/my cat.png", @png}
        ])

      assert Undoc.convert!(binary, images: ask("cat")) ==
               "A ![](../img/my%20cat.png)\n\ncat\n\n![](100%.png)"
    end
  end

  describe "pdf" do
    test "scanned pages have the text of their image" do
      binary = pdf([@page, "", String.replace(@page, "I1", "I2")], [@photo, @photo])
      assert {:error, %{reason: :no_text}} = Undoc.convert(binary)
      assert {:error, %{reason: :no_text}} = Undoc.convert(binary, images: ask(nil))
      asked()

      assert Undoc.convert_pages(binary, images: ask("| a |\n| - |\n\n    code")) ==
               {:ok, ["| a |\n| - |\n\n    code", "", "| a |\n| - |\n\n    code"]}

      assert asked() == List.duplicate(%{data: @jpeg, media_type: "image/jpeg"}, 2)
    end

    test "images go where they are on the page, once, and those outside it are left out" do
      text = fn y, text -> "BT /F1 10 Tf 50 #{y} Td (#{text}) Tj ET\n" end
      draw = "q 100 0 0 100 50 550 cm /I1 Do Q\n"

      content =
        text.(700, "above") <>
          draw <> draw <> text.(500, "below") <> "q 9 0 0 9 700 0 cm /I2 Do Q"

      binary = pdf([content, draw], [@photo, @photo])
      assert Undoc.convert!(binary) == "above\n\nbelow"
      assert Undoc.convert!(binary, images: ask()) == "above\n\nseen\n\nbelow\n\nseen"
      assert [_] = asked()
    end

    test "pixels become a png" do
      # Two bits for each of two pixels, in rows of one byte.
      gray = "/BitsPerComponent 2 /ColorSpace /DeviceGray "
      assert png_of(gray, "ab") == {<<2::32, 2::32, 2, 0, 0, 0, 0>>, nil, <<0, "a", 0, "b">>}

      assert png_of(gray <> "/Decode [1 0]", "ab") ==
               {<<2::32, 2::32, 2, 3, 0, 0, 0>>,
                <<255, 255, 255, 170, 170, 170, 85, 85, 85, 0, 0, 0>>, <<0, "a", 0, "b">>}

      indexed = "/BitsPerComponent 1 /ColorSpace [/Indexed /DeviceRGB 1 <010203>]"

      assert {<<_::64, 1, 3, _::binary>>, <<1, 2, 3, 0, 0, 0>>, _} = png_of(indexed, "ab")
      assert {<<_::64, 1, 0, _::binary>>, nil, _} = png_of("/ImageMask true", "ab")

      # Rows that were filtered keep their filter.
      rgb = "/BitsPerComponent 8 /ColorSpace /DeviceRGB /Filter [/FlateDecode] "
      params = &"/DecodeParms [<< /Predictor #{&1} /Colors 3 /Columns 2 >>]"

      assert {<<_::64, 8, 2, _::binary>>, nil, <<1, "abcdef", 2, "ghijkl">>} =
               png_of(rgb <> params.(15), :zlib.compress(<<1, "abcdef", 2, "ghijkl">>))

      assert {_, nil, <<1, "abcdef", 1, "ghijkl">>} =
               png_of(rgb <> params.(2), :zlib.compress("abcdefghijkl"))

      # Data cut short.
      assert {<<2::32, 1::32, _::binary>>, nil, <<0, "a">>} = png_of(gray, "a")
    end

    test "what can't be given as it is, is left out" do
      gray = "/BitsPerComponent 8 /ColorSpace /DeviceGray "

      for dict <- [
            "/BitsPerComponent 8 /ColorSpace /DeviceCMYK",
            "/BitsPerComponent 8 /ColorSpace [/Separation /Gold /DeviceRGB 9 0 R]",
            # A colour space made of itself.
            "/BitsPerComponent 8 /ColorSpace 101 0 R",
            "/BitsPerComponent 3 /ColorSpace /DeviceGray",
            gray <> "/Decode [0 0.5]",
            gray <> "/Filter /JBIG2Decode",
            gray <> "/Filter /CCITTFaxDecode",
            gray <> "/Filter /JPXDecode",
            # Not JPEG data.
            "/Filter /DCTDecode",
            gray <> "/DecodeParms << /Predictor 15 /Columns 9 >>",
            gray <> "/Width 0",
            gray <> "/Width 99999999999",
            gray <> "/Height -1"
          ],
          do: assert(png_of(dict, String.duplicate("a", 12)) == nil, dict)
    end

    test "colour spaces that go round in a loop end" do
      loop = "110 0 obj [/Indexed 110 0 R 1 (a)] endobj 111 0 obj [111 0 R] endobj trailer"

      for number <- [110, 111] do
        dict = "/Width 1 /Height 1 /BitsPerComponent 8 /ColorSpace #{number} 0 R"
        binary = [@page] |> pdf([{dict, "a"}]) |> String.replace("trailer", loop)
        assert {:error, %{reason: :no_text}} = Undoc.convert(binary, images: ask())
      end
    end

    test "images count for :max_size" do
      dict = "/Width 1000 /Height 5000 /BitsPerComponent 8 /ColorSpace /DeviceGray"
      bomb = :zlib.compress(String.duplicate("0", 5_000_000))
      binary = pdf([@page], [{dict <> " /Filter /FlateDecode", bomb}])

      assert {:error, %{reason: :no_text}} = Undoc.convert(binary, max_size: 1_000_000)

      assert {:error, %{reason: :too_large}} =
               Undoc.convert(binary, max_size: 1_000_000, images: ask())

      assert asked() == []
    end
  end

  describe "a function that fails" do
    test "is an error of its own, also in an archive" do
      binary = docx([1], [{"media/a.png", @png}])

      for {fun, reason} <- [
            {fn _ -> raise "no network" end, %RuntimeError{message: "no network"}},
            {fn _ -> exit(:timeout) end, :timeout},
            {fn _ -> throw(:ball) end, :ball}
          ],
          file <- [binary, zip([{"a.txt", "yes"}, {"b.docx", binary}])] do
        assert {:error, %Undoc.Error{reason: {:images, ^reason}} = error} =
                 Undoc.convert(file, images: fun)

        assert Exception.message(error) =~ ":images function failed"
      end

      for answer <- [{:ok, "text"}, :error, <<255>>] do
        assert {:error, %{reason: {:images, %ArgumentError{}}}} =
                 Undoc.convert(binary, images: ask(answer))
      end
    end
  end

  test "archives and Arcana pass the function on" do
    binary = docx([1], [{"media/a.png", @png}])
    # The same names in two files are two images.
    archive = zip([{"a.docx", binary}, {"b.docx", docx([1], [{"media/a.png", @jpeg}])}])

    assert Undoc.convert!(archive, images: & &1.media_type) ==
             "## File: a.docx\n\n![alt](a.png)\n\nimage/png\n\n" <>
               "## File: b.docx\n\n![alt](a.png)\n\nimage/jpeg"

    assert {:ok, "![alt](a.png)\n\nseen", _} = Undoc.Arcana.parse(binary, images: ask())
  end

  # The data is not checked here, only that the file says the right things of it.
  test "scans compressed like a fax are TIFF files" do
    image = fn params ->
      {"/Width 16 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 1 " <>
         "/Filter /CCITTFaxDecode /DecodeParms << /Columns 16 #{params} >>", "faxdata"}
    end

    tags = fn params ->
      Undoc.convert(pdf(["100 0 0 100 0 0 cm /I1 Do"], [image.(params)]), images: ask())

      for %{data: data, media_type: "image/tiff"} <- asked() do
        <<"II*", 0, at::little-32, _::binary>> = data
        assert binary_part(data, 8, 7) == "faxdata"
        <<count::little-16, entries::binary>> = binary_part(data, at, byte_size(data) - at)

        for <<tag::little-16, _::16, 1::little-32,
              value::little-32 <- binary_part(entries, 0, count * 12)>>,
            into: %{},
            do: {tag, value}
      end
    end

    assert [%{256 => 16, 257 => 2, 259 => 4, 262 => 0, 273 => 8, 279 => 7}] = tags.("/K -1")
    assert [%{262 => 1}] = tags.("/K -1 /BlackIs1 true")
    # Rows without a mark between them, which TIFF readers would not find.
    assert [] = tags.("/K 0")
  end
end
