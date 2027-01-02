defmodule UndocTest do
  use ExUnit.Case, async: true
  doctest Undoc

  alias Undoc.Pdf.{Bidi, Cff, Lzw}

  defp fixture(name), do: Undoc.convert_file!(Path.join("test/fixtures", name))

  defp zip(files) do
    {:ok, {_, binary}} =
      :zip.create(~c"t.zip", for({n, c} <- files, do: {to_charlist(n), c}), [:memory])

    binary
  end

  defp docx(body, extra \\ []) do
    zip([
      {"word/document.xml", ~s(<w:document xmlns:w="w"><w:body>#{body}</w:body></w:document>)}
      | extra
    ])
  end

  defp pdf(objects, trailer \\ "/Root 1 0 R") do
    body = for {n, object} <- objects, do: ["#{n} 0 obj\n", object, "\nendobj\n"]
    IO.iodata_to_binary(["%PDF-1.4\n", body, "trailer\n<< ", trailer, " >>"])
  end

  defp pdf_page(content, font \\ "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>") do
    pdf([
      {1, "<< /Type /Catalog /Pages 2 0 R >>"},
      {2, "<< /Kids [3 0 R] /Resources << /Font << /F1 4 0 R >> >> >>"},
      {3, "<< /Type /Page /Parent 2 0 R /Contents 5 0 R >>"},
      {4, font},
      {5, "<< /Length #{byte_size(content)} >>\nstream\n" <> content <> "\nendstream"}
    ])
  end

  # What MarkItDown's own test suite expects of the same files.
  describe "MarkItDown's fixtures" do
    test "docx" do
      markdown = fixture("test.docx")
      assert markdown =~ "\n# Abstract\n"
      assert markdown =~ "\n## d666f1f7-46cb-42bd-9a39-9a39cf2a509f\n"
      assert markdown =~ "| 13 | 14 | 49e168b7-d2ae-407f-a055-2167576f39a1 | 15 | 16 | 17 |"
      assert markdown =~ "](image1.png)"
    end

    test "docx equations" do
      assert fixture("equations.docx") =~
               "$$\\frac{a}{λ}=\\frac{m}{sin⁡θ}=\\frac{1}{sin⁡45.0^{∘}}=1.41.$$"
    end

    test "pptx" do
      markdown = fixture("test.pptx")
      assert markdown =~ "<!-- Slide number: 2 -->\n# 2cdda5c8-e50e-4db4-b5f0-9722a649f455"
      assert markdown =~ "| 7 | 8 | 9 | 1b92870d-e3b5-4e65-8153-919f4ff45592 | 11 | 12 |"
      assert markdown =~ "### Chart: a3f6004b-6f4f-4ea8-bee3-3741f4dc385f"
      assert markdown =~ "| 2003 | 2003 |"
      assert markdown =~ "Nested Shape\nThis is a nested shape"
      assert markdown =~ "![This phrase of the caption is Human-written.](image2.jpg)"
    end

    test "xlsx" do
      markdown = fixture("test.xlsx")

      assert markdown =~
               "## Sheet1\n\n| Alpha | Beta | Gamma | Delta |\n| --- | --- | --- | --- |"

      assert markdown =~ "| 13 | 14 | 15 | affc7dad-52dc-4b98-9b5d-51e65d8a8ad0 |"
    end

    test "epub" do
      markdown = fixture("test.epub")
      assert markdown =~ "**Authors:** Test Author"
      assert markdown =~ "# Chapter 1: Test Content\n\nThis is a **test** paragraph"
      assert markdown =~ "* A bullet point\n* Another point"
      assert markdown =~ "> This is a blockquote for testing"
    end

    test "ipynb" do
      assert fixture("test_notebook.ipynb") =~ ~s(```python\n)
    end

    test "pdf with embedded fonts" do
      markdown = fixture("test.pdf")
      assert markdown =~ "While there is contemporaneous exploration of multi-agent approaches"
      assert markdown =~ "encourage divergent thinking (Liang et al., 2023), improve factuality"
    end

    test "pdf with standard fonts" do
      markdown = fixture("movie-theater-booking-2024.pdf")
      assert markdown =~ "| Order / Rev: | 2024-12-5678 | Cinema: | Downtown Multiplex |"
      assert markdown =~ "| 12/20/24 | 12/31/24 | 48 | $12,500.00 | $11,250.00 |"
    end
  end

  describe "html" do
    defp html(html), do: Undoc.convert!(html, format: :html)

    test "a page without its first tag" do
      page = "<title>Results</title>\n</head><body><h3>Found</h3><p>One <b>match</b></p>"
      assert Undoc.convert!(page) =~ "### Found\n\nOne **match**"
    end

    test "blocks, emphasis and links" do
      assert html("""
             <html><body><h1>Title</h1><script>x()</script>
             <p>Some <b>bold </b>text, <a href="/a b">a link</a> and
             <a href="javascript:x()">no link</a>.</p><hr>
             <p><img src="data:image/png;base64,AAAA" alt="pic"></p></body></html>
             """) ==
               "# Title\n\nSome **bold** text, [a link](/a%20b) and no link.\n\n---\n\n![pic](data:image/png;base64...)"
    end

    test "nested lists" do
      assert html("<ol start=3><li>a<ul><li>b</li><li>c</li></ul></li><li><p>d</p></li></ol>") ==
               "3. a\n   * b\n   * c\n4. d"
    end

    test "lists in no item, tables with a form inside, and titles in a link" do
      assert html("<ul><li>one</li><ul><li>two</li></ul><li>three</li></ul>") ==
               "* one\n  * two\n* three"

      assert html("<table><form><tr><td>a</td><td>b</td></tr></form></table>") =~ "| a | b |"

      assert html("<a href='/x'><div><h2>Title</h2></div><p>Body</p></a>") ==
               "## [Title](/x)\n\nBody"
    end

    test "the caption of a table goes above it" do
      assert html("<table><caption>Sales</caption><tr><td>a</td></tr></table>") ==
               "Sales\n\n| a |\n| --- |"
    end

    test "words in tags with a space between them stay apart" do
      assert html("<p><b>a</b> <i>b</i>\n<a href='/x' title='> <'>c</a></p>") ==
               ~s|**a** *b* [c](/x "> <")|
    end

    test "highlighted code keeps its lines and spaces" do
      assert html("<pre><b>else:</b>\n\n\n    <b>return</b> 1</pre>") ==
               "```\nelse:\n\n\n    return 1\n```"
    end

    test "code keeps its layout and isn't escaped" do
      assert html("<p>a_b</p><pre><code>x_y = 1\n\n\n  z</code></pre>") ==
               "a\\_b\n\n```\nx_y = 1\n\n\n  z\n```"
    end

    test "powers of ten keep their exponent" do
      assert html(
               "<p>3 × 10<sup>19</sup>, 10<sup>-4</sup>, page 10<sup>3</sup>, x<sup>2</sup></p>"
             ) ==
               "3 × 10^19, 10^-4, page 103, x2"
    end

    test "table cells that span columns and rows" do
      assert html("""
             <table><tr><th>a</th><th colspan=2>b|c</th></tr>
             <tr><td rowspan=2>1</td><td>2</td><td>3</td></tr>
             <tr><td>4</td><td>5<br>6</td></tr></table>
             """) == "| a | b\\|c |  |\n| --- | --- | --- |\n| 1 | 2 | 3 |\n|  | 4 | 5 6 |"
    end
  end

  describe "docx" do
    test "split runs, toggled formatting, tracked changes and tables" do
      body = """
      <w:p><w:r><w:rPr><w:b/></w:rPr><w:t>one </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t>phrase</w:t></w:r>
      <w:r><w:rPr><w:b w:val="0"/></w:rPr><w:t xml:space="preserve"> plain</w:t></w:r>
      <w:del><w:r><w:delText>gone</w:delText></w:r></w:del><w:ins><w:r><w:t> added</w:t></w:r></w:ins></w:p>
      """

      assert Undoc.convert!(docx(body)) == "**one phrase** plain added"
    end

    test "the font Symbol has Greek letters in the place of others" do
      sign = &~s(<w:r><w:sym w:font="#{&1}" w:char="#{&2}"/></w:r>)
      old = ~s(<w:r><w:rPr><w:rFonts w:ascii="Symbol"/></w:rPr><w:t>\uF06D</w:t></w:r>)

      body =
        "<w:p>#{sign.("Symbol", "F06D")}#{old}#{sign.("Symbol", "x")}#{sign.("Wingdings", "F06D")}</w:p>"

      assert Undoc.convert!(docx(body)) == "μμ"
    end

    test "a picture in a text box comes once, and so does a text box in another" do
      rels =
        ~s(<Relationships><Relationship Id="r1" Type="a/image" Target="media/a.png"/></Relationships>)

      box =
        &"<w:p><w:r><w:drawing><w:txbxContent>#{&1}</w:txbxContent></w:drawing></w:r></w:p>"

      body =
        box.(
          box.("<w:p><w:r><w:t>in</w:t></w:r></w:p>") <>
            ~s(<w:p><w:r><w:drawing><blip r:embed="r1"/></w:drawing></w:r></w:p>)
        )

      assert Undoc.convert!(docx(body, [{"word/_rels/document.xml.rels", rels}])) ==
               "in\n\n![](a.png)"
    end

    test "powers of ten keep their exponent" do
      raised = fn text ->
        ~s(<w:r><w:rPr><w:b/><w:vertAlign w:val="superscript"/></w:rPr><w:t>#{text}</w:t></w:r>)
      end

      body =
        "<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>3 × 10</w:t></w:r>#{raised.("19")}</w:p>" <>
          "<w:p><w:r><w:t>x</w:t></w:r>#{raised.("2")}</w:p>"

      assert Undoc.convert!(docx(body)) == "**3 × 10^19**\n\nx**2**"
    end

    test "lists nest, and numbering resumes after a paragraph" do
      item = fn num, level, text ->
        ~s(<w:p><w:pPr><w:numPr><w:ilvl w:val="#{level}"/><w:numId w:val="#{num}"/></w:numPr></w:pPr>) <>
          "<w:r><w:t>#{text}</w:t></w:r></w:p>"
      end

      numbering = """
      <w:numbering xmlns:w="w"><w:abstractNum w:abstractNumId="7">
      <w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl>
      <w:lvl w:ilvl="1"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>
      <w:num w:numId="1"><w:abstractNumId w:val="7"/></w:num></w:numbering>
      """

      body =
        item.(1, 0, "a") <>
          item.(1, 1, "b") <>
          item.(1, 0, "c") <> "<w:p><w:r><w:t>x</w:t></w:r></w:p>" <> item.(1, 0, "d")

      assert Undoc.convert!(docx(body, [{"word/numbering.xml", numbering}])) ==
               "1. a\n   * b\n2. c\n\nx\n\n3. d"
    end

    test "styles based on others, and levels of a paragraph, give titles" do
      style = fn id, inner -> ~s(<w:style w:styleId="#{id}">#{inner}</w:style>) end

      styles =
        ~s(<w:styles xmlns:w="w">) <>
          style.("H", ~s(<w:name w:val="heading 1"/>)) <>
          style.("Mine", ~s(<w:name w:val="Mine"/><w:basedOn w:val="H"/>)) <>
          style.("Toc", ~s(<w:basedOn w:val="H"/><w:pPr><w:outlineLvl w:val="9"/></w:pPr>)) <>
          style.("Loop", ~s(<w:basedOn w:val="Loop"/>)) <> "</w:styles>"

      p = fn props, text -> "<w:p><w:pPr>#{props}</w:pPr><w:r><w:t>#{text}</w:t></w:r></w:p>" end

      body =
        p.(~s(<w:pStyle w:val="Mine"/>), "Inherited") <>
          p.(~s(<w:pStyle w:val="Toc"/>), "Contents") <>
          p.(~s(<w:pStyle w:val="Loop"/>), "Loop") <> p.(~s(<w:outlineLvl w:val="1"/>), "Own")

      assert Undoc.convert!(docx(body, [{"word/styles.xml", styles}])) ==
               "# Inherited\n\nContents\n\nLoop\n\n## Own"
    end

    test "items in a content control, line breaks and rows that start further right" do
      item = fn text ->
        ~s(<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr>) <>
          "<w:r><w:t>#{text}</w:t></w:r></w:p>"
      end

      numbering =
        ~s(<w:numbering xmlns:w="w"><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0">) <>
          ~s(<w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>) <>
          ~s(<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>)

      body = "#{item.("a")}<w:sdt><w:sdtContent>#{item.("b")}</w:sdtContent></w:sdt>#{item.("c")}"

      assert Undoc.convert!(docx(body, [{"word/numbering.xml", numbering}])) == "1. a\n2. b\n3. c"

      assert Undoc.convert!(docx("<w:p><w:r><w:t>one</w:t><w:cr/><w:t>two</w:t></w:r></w:p>")) ==
               "one\ntwo"

      cell = &"<w:tc><w:p><w:r><w:t>#{&1}</w:t></w:r></w:p></w:tc>"

      table =
        "<w:tbl><w:tr>#{cell.("a")}#{cell.("b")}</w:tr>" <>
          ~s(<w:tr><w:trPr><w:gridBefore w:val="1"/></w:trPr>#{cell.("under b")}</w:tr></w:tbl>)

      assert Undoc.convert!(docx(table)) =~ ~r/^\| +\| under b \|$/m
    end

    test "parts with other names, and links of the notes" do
      rels = fn list ->
        inner =
          for {id, type, target} <- list,
              do: ~s(<Relationship Id="#{id}" Type="t/#{type}" Target="#{target}"/>)

        "<Relationships>#{inner}</Relationships>"
      end

      note =
        ~s(<w:footnotes xmlns:w="w" xmlns:r="r"><w:footnote w:id="2"><w:p><w:hyperlink r:id="r1">) <>
          "<w:r><w:t>site</w:t></w:r></w:hyperlink></w:p></w:footnote></w:footnotes>"

      word =
        zip([
          {"_rels/.rels", rels.([{"r1", "officeDocument", "word/document2.xml"}])},
          {"word/document2.xml",
           ~s(<w:document xmlns:w="w"><w:body><w:p><w:r><w:t>Hi</w:t></w:r></w:p></w:body></w:document>)},
          {"word/_rels/document2.xml.rels",
           rels.([{"r1", "image", "media/a.png"}, {"r2", "footnotes", "notes.xml"}])},
          {"word/notes.xml", note},
          {"word/_rels/notes.xml.rels", rels.([{"r1", "hyperlink", "/right"}])}
        ])

      assert Undoc.convert!(word) == "Hi\n\n[^2]: [site](right)"

      excel =
        zip([
          {"xl/workbook.xml",
           ~s(<workbook xmlns:r="r"><sheets><sheet name="S" r:id="r1"/></sheets></workbook>)},
          {"xl/_rels/workbook.xml.rels",
           rels.([{"r1", "worksheet", "s.xml"}, {"r2", "sharedStrings", "strings.xml"}])},
          {"xl/strings.xml", "<sst><si><t>hello</t></si></sst>"},
          {"xl/s.xml",
           ~s(<worksheet><sheetData><row><c r="A1" t="s"><v>0</v></c></row></sheetData></worksheet>)}
        ])

      assert Undoc.convert!(excel) =~ "hello"
    end

    test "footnotes" do
      notes =
        ~s(<w:footnotes xmlns:w="w"><w:footnote w:id="2"><w:p><w:r><w:t>note</w:t></w:r></w:p></w:footnote></w:footnotes>)

      body = ~s(<w:p><w:r><w:t>text</w:t></w:r><w:r><w:footnoteReference w:id="2"/></w:r></w:p>)

      assert Undoc.convert!(docx(body, [{"word/footnotes.xml", notes}])) ==
               "text[^2]\n\n[^2]: note"
    end
  end

  test "xlsx dates, booleans, inline strings and prefixed elements" do
    files = [
      {"xl/workbook.xml",
       ~s(<x:workbook xmlns:x="x" xmlns:r="r"><x:sheets><x:sheet name="S" r:id="r1"/></x:sheets></x:workbook>)},
      {"xl/_rels/workbook.xml.rels",
       ~s(<Relationships><Relationship Id="r1" Type="a/worksheet" Target="/xl/s.xml"/></Relationships>)},
      {"xl/styles.xml",
       ~s(<styleSheet><numFmts><numFmt numFmtId="164" formatCode="yyyy\\-mm"/><numFmt numFmtId="165" formatCode="0.0&quot;days&quot;"/></numFmts>) <>
         ~s(<cellXfs><xf numFmtId="0"/><xf numFmtId="164"/><xf numFmtId="22"/><xf numFmtId="165"/></cellXfs></styleSheet>)},
      {"xl/s.xml",
       ~s(<x:worksheet xmlns:x="x"><x:sheetData><x:row><x:c r="A1" t="inlineStr"><x:is><x:t>h</x:t></x:is></x:c></x:row>) <>
         ~s(<x:row><x:c r="A2" s="1"><x:v>45658</x:v></x:c><x:c r="C2" s="2"><x:v>45658.75</x:v></x:c>) <>
         ~s(<x:c r="B2" t="s"/><x:c r="D2" t="b"><x:v>1</x:v></x:c><x:c r="XFD2" s="3"><x:v>1.5</x:v></x:c></x:row></x:sheetData></x:worksheet>)}
    ]

    assert Undoc.convert!(zip(files)) ==
             "## S\n\n| h |  |  |  |\n| --- | --- | --- | --- |\n| 2025-01-01 | 2025-01-01 18:00:00 | TRUE | 1.5 |"
  end

  test "spreadsheet durations, and numbers that can't be dates" do
    alias Undoc.Xlsx
    assert Xlsx.date_kind(170, "[h]:mm") == :duration
    assert Xlsx.date_kind(170, "[Red]0.00") == nil
    assert Xlsx.date_kind(170, "[$-409]d\\-mmm") == :date
    assert Xlsx.date(1.5, :duration, Xlsx.epoch("0")) == "36:00:00"
    assert Xlsx.date(-0.25, :duration, Xlsx.epoch("0")) == "-6:00:00"
    assert Xlsx.date(1.5, :date, Xlsx.epoch("0")) == "1900-01-01 12:00:00"
    assert Xlsx.date(-1.0, :date, Xlsx.epoch("0")) == nil
    assert Xlsx.date(1.0e300, :date, Xlsx.epoch("0")) == nil
  end

  describe "xls" do
    test "cells, dates and strings that go on over many records" do
      # The same content as MarkItDown's xlsx.
      assert fixture("test.xls") =~ "## Sheet1\n\n| Alpha | Beta | Gamma | Delta |"

      markdown = fixture("strings.xls")

      assert markdown =~
               "| ciao | 日本 | 1 | 2.5 | -3 | 0.07 | 123456789.25 | TRUE |\n" <>
                 "| --- | --- | --- | --- | --- | --- | --- | --- |\n| 2024-05-06 |"

      for i <- 1..399 do
        text = String.trim("#{if rem(i, 3) == 0, do: "漢", else: "è"}string #{i} #{x(rem(i, 50))}")
        assert markdown =~ "\n| #{text} | #{i} |"
      end
    end

    test "damaged ones return" do
      file = File.read!("test/fixtures/strings.xls")

      for at <- 0..(byte_size(file) - 4)//199 do
        <<before::binary-size(^at), _::32, rest::binary>> = file
        assert {tag, _} = Undoc.convert(<<before::binary, -1::32, rest::binary>>)
        assert tag in [:ok, :error]
      end
    end

    defp x(n), do: String.duplicate("x", n)
  end

  test "xml that isn't well formed, and what the parser has to know" do
    alias Undoc.Xml

    assert Xml.parse(
             "<?xml version='1.0'?><!DOCTYPE a><!-- < --><p:a x:b = 'c&amp;\"'>1 &lt;&#x41;&#66;<![CDATA[<&]]><c/></p:a >"
           ) ==
             {"a", [{"x:b", "c&\""}], ["1 <AB", "<&", {"c", [], []}]}

    for bad <- [
          "",
          "<a>",
          "<a></b>",
          "</a>",
          "<a b></a>",
          "<a b=c/>",
          "<a b='c/>",
          "<a>&x;</a>",
          "<a>&#0;</a>",
          "< a/>",
          "<!DOCTYPE a [<!ENTITY x 'y'>]><a/>"
        ] do
      assert_raise Undoc.Error, fn -> Xml.parse(bad) end
    end
  end

  describe "pdf" do
    test "spaces, lines and paragraphs come from positions" do
      content =
        "BT /F1 10 Tf 14 TL 50 700 Td [(Hel) 20 (lo) -400 (world)] TJ T* (next \\(line\\)) Tj 0 -40 Td (par\\351) Tj ET"

      font = "<< /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
      assert Undoc.convert!(pdf_page(content, font)) == "Hello world\nnext (line)\n\nparé"
    end

    test "a title drawn last goes first, and columns stay apart" do
      at = fn x, y, text -> "BT /F1 10 Tf #{x} #{y} Td (#{text}) Tj ET\n" end

      content =
        at.(50, 700, "left one") <>
          at.(50, 660, "left two") <>
          at.(300, 700, "right one") <> at.(300, 660, "right two") <> at.(50, 750, "Title")

      assert Undoc.convert!(pdf_page(content)) ==
               "Title\n\nleft one\n\nleft two\n\nright one\n\nright two"
    end

    defp text(x, y, text), do: "BT /F1 10 Tf #{x} #{y} Td (#{text}) Tj ET\n"

    test "tables with lines, merged cells and wrapped text" do
      lines =
        "50 700 300 60 re S 50 740 m 350 740 l S 50 720 m 350 720 l S 200 700 m 200 740 l S\n"

      content =
        lines <>
          text(60, 745, "Merged header") <>
          text(60, 731, "wrapped") <>
          text(60, 722, "text") <>
          text(210, 725, "b") <>
          text(60, 705, "c") <> text(210, 705, "d") <> text(50, 650, "After")

      assert Undoc.convert!(pdf_page(content)) ==
               "| Merged header | |\n| --- | --- |\n| wrapped text | b |\n| c | d |\n\nAfter"
    end

    test "a word over the line between two cells stays whole" do
      lines = "50 700 300 40 re S 50 720 m 350 720 l S 200 700 m 200 740 l S\n"

      content =
        lines <>
          text(60, 725, "Name") <>
          text(210, 725, "Size") <> text(180, 705, "Masked") <> text(300, 705, "b")

      refute Undoc.convert!(pdf_page(content)) =~ ~r/M\w* \|.*d/
    end

    test "tables with lines can hold only marks" do
      lines =
        "50 700 300 60 re S 50 740 m 350 740 l S 50 720 m 350 720 l S 150 700 m 150 760 l S 250 700 m 250 760 l S\n"

      content =
        lines <>
          for {row, y} <- [{~w(Tag A B), 745}, {~w(alter X -), 725}, {~w(go - X), 705}],
              {cell, x} <- Enum.zip(row, [60, 160, 260]),
              into: "",
              do: text(x, y, cell)

      assert Undoc.convert!(pdf_page(content)) ==
               "| Tag | A | B |\n| --- | --- | --- |\n| alter | X | - |\n| go | - | X |"
    end

    defp rows(rows, xs) do
      for {row, i} <- Enum.with_index(rows),
          {cell, x} <- Enum.zip(row, xs),
          cell != nil,
          into: "",
          do: text(x, 700 - i * 12, cell)
    end

    test "a line with one cell names a group of rows of a table without lines" do
      data = [
        ["System", "Dev", "Test"],
        ["First one", "1.5", "2.5"],
        ["Second one", "3.5", "4.5"],
        [nil, "Ours"],
        ["Third one", "5.5", "6.5"],
        ["Fourth one", "7.5", "8.5"]
      ]

      assert Undoc.convert!(pdf_page(rows(data, [50, 200, 300]))) ==
               "| System | Dev | Test |\n| --- | --- | --- |\n| First one | 1.5 | 2.5 |\n" <>
                 "| Second one | 3.5 | 4.5 |\n| | Ours | |\n| Third one | 5.5 | 6.5 |\n" <>
                 "| Fourth one | 7.5 | 8.5 |"
    end

    test "a title in larger type is between two tables, not in one" do
      table = [["Month", "Shows", "Net"], ["June", "10", "1.5"], ["July", "20", "2.5"]]
      title = "BT /F1 14 Tf 50 660 Td (Totals) Tj ET\n"

      below =
        for {row, i} <- Enum.with_index(table),
            {cell, x} <- Enum.zip(row, [50, 200, 300]),
            into: "",
            do: text(x, 642 - i * 12, cell)

      markdown = Undoc.convert!(pdf_page(rows(table, [50, 200, 300]) <> title <> below))
      assert length(Undoc.tables(markdown)) == 2
      assert markdown =~ ~r/^#* ?Totals$/m
    end

    test "names with a number are part of the header, and a small mark of its line" do
      data = [["Method", "SST-2", "RTE"], ["Base", "91.5", "80.1"], ["Large", "93.5", "82.1"]]
      mark = "BT /F1 6 Tf 73 692 Td (L) Tj ET\n"
      title = text(200, 712, "Dev-1 set")

      assert Undoc.convert!(pdf_page(title <> rows(data, [50, 200, 300]) <> mark)) =~
               ~r/\| BaseL \| 91.5 \| 80.1 \|/
    end

    test "tables without lines come from columns that line up" do
      rows = [{"Item", "Qty", "Price"}, {"Pen", "", "1.50"}, {"Paper", "10", "4.00"}]

      content =
        for {{a, b, c}, i} <- Enum.with_index(rows), into: text(50, 740, "Invoice") do
          y = 700 - i * 15
          text(50, y, a) <> text(150, y, b) <> text(250, y, c)
        end

      assert Undoc.convert!(pdf_page(content)) ==
               "Invoice\n\n| Item | Qty | Price |\n| --- | --- | --- |\n| Pen | | 1.50 |\n| Paper | 10 | 4.00 |"
    end

    test "prose in three columns is not a table" do
      content =
        for i <- 0..4, x <- [50, 230, 410], into: "" do
          text(x, 700 - i * 12, "some words of running prose")
        end

      refute Undoc.convert!(pdf_page(content)) =~ "|"
    end

    test "titles come from the font size" do
      line = fn size, y, text -> "BT /F1 #{size} Tf 50 #{y} Td (#{text}) Tj ET\n" end

      content =
        line.(20, 700, "The title") <>
          line.(14, 660, "A section") <>
          line.(10, 645, "Body text right below its title.") <> line.(10, 633, "And more of it.")

      assert Undoc.convert!(pdf_page(content)) ==
               "# The title\n\n## A section\n\nBody text right below its title.\nAnd more of it."
    end

    test "numbered bold lines are subtitles, other bold text isn't" do
      bold = fn y, text -> "BT /F2 10 Tf 50 #{y} Td (#{text}) Tj ET\n" end

      page =
        pdf_page(
          "BT /F1 16 Tf 50 740 Td (Title) Tj ET\n" <>
            bold.(700, "2.1 Set up") <>
            text(50, 687, "Body text that is long enough.") <>
            bold.(650, "Total due") <>
            bold.(610, "2.1 Set up 14") <> text(50, 570, "More body text.")
        )

      page =
        String.replace(
          page,
          "/F1 4 0 R",
          "/F1 4 0 R /F2 << /Subtype /Type1 /BaseFont /Helvetica-Bold >>"
        )

      assert Undoc.convert!(page) ==
               "# Title\n\n## 2.1 Set up\n\nBody text that is long enough.\n\nTotal due\n\n2.1 Set up 14\n\nMore body text."
    end

    test "a title over several columns doesn't hide the table below it" do
      rows =
        for {name, i} <- Enum.with_index(~w(Small Medium Large)) do
          y = 660 - i * 14

          text(50, y, name) <>
            text(150, y, "12#{i}M") <> text(250, y, "76#{i}") <> text(350, y, "0.5M")
        end

      content =
        text(50, 688, "Name") <>
          text(170, 688, "Measured on both, twice") <>
          text(50, 674, "Model") <>
          text(150, 674, "Params") <>
          text(250, 674, "Width") <>
          text(350, 674, "Batch") <> Enum.join(rows)

      assert Undoc.convert!(pdf_page(content)) =~
               "| Name Model | Measured on both, twice Params | Measured on both, twice Width | Batch |\n| --- | --- | --- | --- |\n| Small | 120M | 760 | 0.5M |"
    end

    test "a title belongs to all the columns it is centred on, and close titles stay apart" do
      rows =
        for i <- 0..2 do
          y = 660 - i * 14

          text(50, y, "Row #{i}") <>
            Enum.map_join(1..4, &text(60 + &1 * 80, y, "#{&1}#{i}.5")) <>
            text(460, y, "8#{i}.5") <> text(510, y, "9#{i}.5")
        end

      # The first title is over the two columns in the middle of its four.
      content =
        text(221, 674, "Amount to pay now") <>
          text(455, 674, "Size") <> text(490, 674, "Learning rate") <> Enum.join(rows)

      amounts = String.duplicate("Amount to pay now | ", 4)

      assert Undoc.convert!(pdf_page(content)) =~
               "| | #{amounts}Size | Learning rate |\n| --- | --- | --- | --- | --- | --- | --- |\n" <>
                 "| Row 0 | 10.5 | 20.5 | 30.5 | 40.5 | 80.5 | 90.5 |"
    end

    test "a table beside a column of text stays apart from it" do
      prose = "this is a line of the text in the other column"
      left = for i <- 0..9, into: "", do: text(50, 700 - i * 12, "#{i} #{prose}")
      # A little lower than the lines of the text, as columns often are.
      right =
        for {row, i} <- Enum.with_index(~w(One Two Three)),
            {cell, x} <- [{row, 320}, {"#{i}1.5", 400}, {"#{i}2.5", 428}, {"#{i}3.5", 500}],
            into: "",
            do: text(x, 698 - i * 12, cell)

      more = for i <- 4..9, into: "", do: text(320, 700 - i * 12, "#{i} #{prose}")

      markdown = Undoc.convert!(pdf_page(left <> right <> more))

      assert markdown =~
               "| | | | |\n| --- | --- | --- | --- |\n| One | 01.5 | 02.5 | 03.5 |\n| Two | 11.5 | 12.5 | 13.5 |\n| Three | 21.5 | 22.5 | 23.5 |"

      assert markdown =~ "0 #{prose}\n1 #{prose}\n2 #{prose}\n3 #{prose}"
    end

    test "a table over both columns stays whole" do
      prose = "this is a line of the text in the other column"

      table =
        for {row, i} <- Enum.with_index(~w(One Two Three)),
            {cell, x} <- [{row, 50}, {"#{i}1.5", 150}, {"#{i}2.5", 350}, {"#{i}3.5", 450}],
            into: "",
            do: text(x, 760 - i * 12, cell)

      caption =
        text(
          50,
          720,
          "Table 1: a caption that goes over the whole width of the page, as wide as both columns are"
        )

      columns =
        for x <- [50, 320], i <- 0..9, into: "", do: text(x, 690 - i * 12, "#{i} #{prose}")

      assert Undoc.convert!(pdf_page(table <> caption <> columns)) =~
               "| Two | 11.5 | 12.5 | 13.5 |"
    end

    test "of two sizes with as much text, the larger one is no title" do
      small =
        for y <- 780..625//-12, do: "BT /F1 8 Tf 50 #{y} Td (Net sales of the year) Tj ET\n"

      large =
        for y <- 600..60//-40, do: "BT /F1 9.5 Tf 50 #{y} Td (Net sales of a year) Tj ET\n"

      refute Undoc.convert!(pdf_page(Enum.join(small ++ large))) =~ "#"
    end

    test "a page with little text has a title" do
      content =
        "BT /F1 24 Tf 50 700 Td (The office is closed) Tj ET\n" <>
          text(50, 650, "Until the second of May")

      assert "# The office is closed\n\n" <> _ = Undoc.convert!(pdf_page(content))
    end

    test "a page on its side has titles" do
      title = "BT /F1 20 Tf 0 1 -1 0 100 50 Tm (Annual Report) Tj ET\n"
      line = "BT /F1 10 Tf 0 1 -1 0 X 50 Tm (Some text that goes on for a while here.) Tj ET\n"
      lines = for x <- [140, 152, 164], do: String.replace(line, "X", "#{x}")
      page = pdf_page(title <> Enum.join(lines))

      assert "# Annual Report\n\nSome" <> _ =
               page
               |> String.replace(
                 "/Type /Page /",
                 "/Type /Page /Rotate 90 /MediaBox [0 0 600 800] /"
               )
               |> Undoc.convert!()
    end

    test "borders drawn as thin filled shapes are lines" do
      shape = fn x, y, w, h ->
        "#{x} #{y} m #{x + w} #{y} l #{x + w} #{y + h} l #{x} #{y + h} l h f\n"
      end

      lines =
        for(y <- [60, 80, 100], do: shape.(40, y, 200, 0.5)) ++
          for x <- [40, 140, 240], do: shape.(x, 60, 0.5, 40)

      words =
        text(45, 85, "Name") <>
          text(145, 85, "Price") <> text(45, 65, "Tea") <> text(145, 65, "250")

      assert Undoc.convert!(pdf_page(Enum.join(lines) <> words)) ==
               "| Name | Price |\n| --- | --- |\n| Tea | 250 |"
    end

    test "powers of ten keep their exponent, and other raised numbers stay as they are" do
      raised = fn x, y, text -> "BT /F1 7 Tf #{x} #{y + 4} Td (#{text}) Tj ET\n" end

      content =
        text(50, 700, "3 x 10") <>
          raised.(78, 700, "19") <>
          text(50, 660, "x") <>
          raised.(55, 660, "2") <>
          text(50, 620, "page 10") <>
          raised.(85, 620, "3") <>
          text(50, 580, "about 10") <> raised.(89, 580, "-4") <> text(97, 580, "m")

      assert Undoc.convert!(pdf_page(content)) == "3 x 10^19\n\nx2\n\npage 103\n\nabout 10^-4 m"
    end

    test "text drawn twice to look bold counts once" do
      content = text(50, 700, "Total") <> text(50.3, 700, "Total") <> text(50, 660, "ll")
      assert Undoc.convert!(pdf_page(content)) == "Total\n\nll"

      # A large title, with the shadow of each letter drawn before it.
      title =
        for {letter, i} <- Enum.with_index(~w(C O R N)),
            d <- [1.2, 0],
            into: "",
            do: "BT /F1 30 Tf #{50 + i * 22 + d} #{700 - d} Td (#{letter}) Tj ET\n"

      assert Undoc.convert!(pdf_page(title <> text(50, 600, "Text"))) =~ "CORN"
    end

    test "the text of OCR under a scan, whose sizes are guesses, is no title" do
      lines =
        for {size, i} <- Enum.with_index([8, 9.5, 7, 10, 8.5, 7.5, 9, 8]), into: "" do
          "BT 3 Tr /F1 #{size} Tf 50 #{600 - i * 30} Td (Some words that were read number #{i}) Tj ET\n"
        end

      title = "BT 3 Tr /F1 20 Tf 50 700 Td (The title) Tj ET\n"
      markdown = Undoc.convert!(pdf_page(title <> lines))
      assert "# The title\n\nSome words" <> rest = markdown
      refute rest =~ "#"
    end

    test "lines far from each other are the body, and not the notes below them" do
      lines =
        for i <- 0..69, into: "" do
          "BT /F1 12 Tf 50 #{3200 - i * 40} Td (A line of the body, number #{i}, as long as most lines of a page are) Tj ET\n"
        end

      notes =
        for i <- 0..5, j <- 0..2, into: "" do
          "BT /F1 9 Tf 50 #{380 - i * 50 - j * 10} Td (A note in small letters, on more lines than one, which makes it a long block) Tj ET\n"
        end

      refute Undoc.convert!(pdf_page(lines <> notes)) =~ "#"
    end

    test "words of a table are apart in fonts that don't give their widths" do
      font =
        "<< /Type /Font /Subtype /Type1 /BaseFont /Own /FontDescriptor << /MissingWidth 1000 >> /FirstChar 0 /Widths [0] >>"

      word = fn x, y, text ->
        for {c, i} <- Enum.with_index(String.graphemes(text)),
            into: "",
            do: "BT /F1 10 Tf #{x + i * 4} #{y} Td (#{c}) Tj ET\n"
      end

      rows =
        for {row, i} <-
              Enum.with_index([
                ~w(Name Born Town),
                ["Ada Lane", "1815", "Rome"],
                ["Bo Diaz", "1912", "Oslo"]
              ]),
            {cell, j} <- Enum.with_index(row),
            into: "",
            do: word.(50 + j * 120, 700 - i * 14, cell)

      assert Undoc.convert!(pdf_page(rows, font)) =~ "| Ada Lane | 1815 | Rome |"
    end

    test "every character of the standard encodings and of the fonts with signs" do
      show = fn codes, font ->
        Undoc.convert!(pdf_page("BT /F1 12 Tf 20 150 Td (#{codes}) Tj ET", font))
      end

      font = fn name, rest -> "<< /Subtype /Type1 /BaseFont /#{name} #{rest} >>" end

      assert show.("it\\251s \\256nd \\257ow \\267 \\261 \\252q\\272 `q'", font.("Helvetica", "")) ==
               "it's find flow • – “q” ‘q’"

      assert show.("\\177 one", font.("Helvetica", "/Encoding /WinAnsiEncoding")) == "• one"
      assert show.("abc \\245 \\263 \\345", font.("Symbol", "")) == "αβχ ∞ ≥ ∑"
      assert show.("l n 3 H", font.("ZapfDingbats", "")) == "● ■ ✓ ★"

      names =
        "/Encoding << /Differences [1 /a.sc /f_f_i /uni00660069 /u1F600 /Tcommaaccent /uniZZZZ] >>"

      assert show.("\\001\\002\\003\\004\\005\\006", font.("Helvetica", names)) == "affifi😀Ţ"

      names = "/Encoding << /Differences [1 /Ohm /foursuperior /6 /.] >>"
      assert show.("\\001\\002\\003\\004", font.("Helvetica", names)) == "Ω⁴6."
      names = "/Encoding << /Differences [1 /a71 /a20] >>"
      assert show.("\\001\\002", font.("ZapfDingbats", names)) == "●✔"
    end

    test "titles in small capitals, and titles with a word split in two" do
      small_caps = fn y, [{a, b}, {c, d}] ->
        "BT /F1 12 Tf 50 #{y} Td (#{a}) Tj /F1 9.6 Tf (#{b}) Tj /F1 12 Tf ( #{c}) Tj /F1 9.6 Tf (#{d}) Tj ET\n"
      end

      body =
        for i <- 0..5, into: "", do: text(50, 600 - i * 12, "All about language models and art.")

      content =
        "BT /F1 18 Tf 50 740 Td (MODELS OF LAN-) Tj 0 -20 Td (GUAGE AND GPT-) Tj ET\n" <>
          small_caps.(660, [{"1 I", "NTRODUCTION"}, {"T", "O IT"}]) <> body

      assert "# MODELS OF LANGUAGE AND GPT-\n\n## 1 INTRODUCTION TO IT\n\nAll about" <> _ =
               Undoc.convert!(pdf_page(content))
    end

    test "a footnote drawn first goes below its column" do
      lines = fn x, name -> for i <- 0..5, into: "", do: text(x, 700 - i * 30, "#{name} #{i}") end
      content = text(50, 100, "note") <> lines.(50, "left") <> lines.(300, "right")
      column = fn name -> Enum.map_join(0..5, "\n\n", &"#{name} #{&1}") end

      assert Undoc.convert!(pdf_page(content)) ==
               column.("left") <> "\n\nnote\n\n" <> column.("right")
    end

    test "columns of figures give the rows of a table that has no lines between them" do
      lines =
        "50 600 400 160 re S 50 740 m 450 740 l S 200 600 m 200 760 l S 320 600 m 320 760 l S\n"

      rows = [
        {"Gold stock", "11,041", 700},
        {"Net portfolio holdings", nil, 684},
        {"of some fund", "213", 672},
        {"Float", "579", 656}
      ]

      content =
        lines <>
          text(60, 745, "Assets") <>
          text(210, 745, "Average") <>
          text(330, 745, "Change") <>
          for {name, figure, y} <- rows, into: "" do
            figures =
              if figure, do: text(230, y, figure) <> text(325, y, "-") <> text(400, y, "5,349")

            "#{text(60, y, name)}#{figures}"
          end

      assert Undoc.convert!(pdf_page(content)) == """
             | Assets | Average | Change |
             | --- | --- | --- |
             | Gold stock | 11,041 | - 5,349 |
             | Net portfolio holdings of some fund | 213 | - 5,349 |
             | Float | 579 | - 5,349 |\
             """
    end

    test "no text of a cell is lost below the last figure of its table" do
      # The names are all in one cell, and there are lines under some figures only.
      lines =
        "50 560 400 200 re S 50 740 m 450 740 l S 200 560 m 200 760 l S 320 560 m 320 760 l S\n" <>
          "200 640 m 450 640 l S\n"

      rows = [
        {"Gold stock", "11,041", 700},
        {"Float", "213", 684},
        {"Loans", "579", 668},
        {"Total assets", "11,833", 620},
        {"Not counted:", nil, 604},
        {"coins at home", nil, 590}
      ]

      content =
        lines <>
          text(60, 745, "Assets") <>
          text(210, 745, "Average") <>
          text(330, 745, "Change") <>
          for {name, figure, y} <- rows, into: "" do
            figures = if figure, do: text(230, y, figure) <> text(400, y, "5,349")
            "#{text(60, y, name)}#{figures}"
          end

      assert Undoc.convert!(pdf_page(content)) == """
             | Assets | Average | Change |
             | --- | --- | --- |
             | Gold stock | 11,041 | 5,349 |
             | Float | 213 | 5,349 |
             | Loans | 579 | 5,349 |
             | Total assets Not counted: coins at home | 11,833 | 5,349 |\
             """
    end

    test "figures side by side with no line between them are columns" do
      lines =
        "50 700 400 60 re S 50 740 m 450 740 l S 50 720 m 450 720 l S 200 700 m 200 760 l S 390 700 m 390 760 l S\n"

      content =
        lines <>
          for {row, y} <- [
                {["Rating", "MIN", "MAX", "UNIT"], 745},
                {["Supply", nil, "18", "V"], 725},
                {["Storage", "-65", "150", "C"], 705}
              ],
              {cell, x} <- Enum.zip(row, [60, 210, 300, 400]),
              cell != nil,
              into: "",
              do: text(x, y, cell)

      assert Undoc.convert!(pdf_page(content)) == """
             | Rating | MIN | MAX | UNIT |
             | --- | --- | --- | --- |
             | Supply | | 18 | V |
             | Storage | -65 | 150 | C |\
             """
    end

    test "a table on its side is a table, with lines and without" do
      upright =
        text(60, 745, "Name") <>
          text(210, 745, "Size") <> text(60, 725, "First") <> text(210, 725, "1.5")

      lines = "50 720 300 40 re S 50 740 m 350 740 l S 200 720 m 200 760 l S\n"
      data = [["System", "Dev", "Test"], ["First", "1.5", "2.5"], ["Second", "3.5", "4.5"]]

      for turn <- ["0 1 -1 0 800 0", "0 -1 1 0 0 800", "-1 0 0 -1 800 800"] do
        assert Undoc.convert!(pdf_page("#{turn} cm\n" <> lines <> upright)) ==
                 "| Name | Size |\n| --- | --- |\n| First | 1.5 |"

        assert Undoc.convert!(pdf_page("#{turn} cm\n" <> rows(data, [50, 200, 300]))) ==
                 "| System | Dev | Test |\n| --- | --- | --- |\n| First | 1.5 | 2.5 |\n| Second | 3.5 | 4.5 |"
      end
    end

    test "a last row with a figure under two columns stays in the table" do
      data = [
        ["System", "Dev", "Cost A", "Cost B"],
        ["First", "1.5", "2.5", "3.5"],
        ["Second", "4.5", "5.5", "6.5"],
        ["Third", "7.5", "8.5", "9.5"]
      ]

      content =
        rows(data, [50, 150, 250, 300]) <>
          text(50, 652, "Ours") <> text(150, 652, "0.5") <> text(268, 652, "1234.5678")

      assert Undoc.convert!(pdf_page(content)) =~
               "| Third | 7.5 | 8.5 | 9.5 |\n| Ours | 0.5 | 1234.5678 | |"
    end

    test "a currency sign goes with the figure after it" do
      data = [
        ["Sales", "$", "69.5", "$", "67.1"],
        ["Services", nil, "24.9", nil, "22.3"],
        ["Total", "$", "94.4", "$", "89.4"]
      ]

      assert Undoc.convert!(pdf_page(rows(data, [50, 150, 180, 207, 240]))) == """
             | | | |
             | --- | --- | --- |
             | Sales | $ 69.5 | $ 67.1 |
             | Services | 24.9 | 22.3 |
             | Total | $ 94.4 | $ 89.4 |\
             """
    end

    test "a row of years is the header of a table" do
      data = [["Product", "2024", "2025"], ["Green", "41.5", "48.5"], ["Black", "36.5", "35.5"]]

      assert "| Product | 2024 | 2025 |\n| ---" <> _ =
               Undoc.convert!(pdf_page(rows(data, [50, 200, 300])))
    end

    test "a year in a row of data doesn't make it the header" do
      data = [["Rome", "1998", "12"], ["Oslo", "2001", "15"], ["Bonn", "2004", "18"]]
      assert "| | | |\n" <> _ = Undoc.convert!(pdf_page(rows(data, [50, 200, 300])))
    end

    test "a drawing that repeats its labels is not a table" do
      data = [
        ["Transaction", "Transaction", "Transaction"],
        ["Owner 1", "Owner 2", "Owner 3"],
        ["Public Key", "Public Key", "Public Key"]
      ]

      refute Undoc.convert!(pdf_page(rows(data, [50, 200, 350]))) =~ "|"
    end

    test "the number of a title gives its level when the size doesn't" do
      title = fn y, text -> "BT /F1 14 Tf 50 #{y} Td (#{text}) Tj ET\n" end

      content =
        title.(700, "3 Results") <>
          title.(660, "3.1 Speed") <>
          title.(620, "3.1.2 Large files") <>
          title.(580, "Notes") <>
          for(i <- 0..8, into: "", do: text(50, 540 - i * 12, "Some words of the body"))

      assert Undoc.convert!(pdf_page(content)) =~
               "# 3 Results\n\n## 3.1 Speed\n\n### 3.1.2 Large files\n\n# Notes\n\n"
    end

    test "large text above turned text is the name of a figure" do
      turned = "BT /F1 10 Tf 0 1 -1 0 60 640 Tm (turned words) Tj ET\n"
      body = for i <- 0..5, into: "", do: text(50, 600 - i * 12, "Some words of the body")
      content = "BT /F1 20 Tf 50 700 Td (Some figure) Tj ET\n" <> turned <> body

      assert "Some figure\n\n" <> _ = Undoc.convert!(pdf_page(content))
    end

    test "labels of a drawing that mix in one line are not a table" do
      columns = [50, 200, 350]

      place = fn y, texts ->
        for {x, t} <- Enum.zip(columns, texts), into: "", do: text(x, y, t)
      end

      figures =
        place.(710, ["First", "Second", "Third"]) <>
          place.(690, ["3x3x192", "1x1x128", "7x7x64"]) <>
          place.(670, ["1x1x256", "3x3x512", "1x1x512"])

      assert Undoc.convert!(pdf_page(figures)) =~ "|"
      mixed = figures <> place.(687, ["2x2-s-2", "3x3-s-2", "2x2-s-1"])
      refute Undoc.convert!(pdf_page(mixed)) =~ "|"

      # A figure can have a small one above another beside it.
      marks =
        for x <- columns, dy <- [4, -2], into: "" do
          "BT /F1 6 Tf #{x + 40} #{690 + dy} Td (0.12) Tj ET\n"
        end

      assert Undoc.convert!(pdf_page(figures <> marks)) =~ "|"
    end

    test "a formula with a square bracket in two cells is not a table" do
      content =
        rows([["total", "sum 1.5", "[", "]"], ["rate", "1.25", "2.5", "3.5"]], [50, 150, 250, 350])

      refute Undoc.convert!(pdf_page(content)) =~ "|"
    end

    test "the parts of a formula are not a table" do
      content =
        for {row, y} <- [{~w(a b x), 700}, {~w(c d y), 686}, {~w(e f z), 672}],
            {part, x} <- Enum.zip(row, [50, 150, 250]),
            into: "",
            do: text(x, y, part)

      refute Undoc.convert!(pdf_page(content)) =~ "|"
    end

    test "words split at the end of a line are joined as the document writes them" do
      lines = ["We require-", "ments a well-", "known form.", "The well-known one."]

      content =
        for {line, i} <- Enum.with_index(lines), into: "", do: text(50, 700 - i * 14, line)

      assert Undoc.convert!(pdf_page(content)) ==
               "We requirements a well-known form.\nThe well-known one."
    end

    test "a compact font file says what its codes draw" do
      index = fn items ->
        {offsets, _} = Enum.map_reduce(items, 1, &{&2 + byte_size(&1), &2 + byte_size(&1)})
        <<length(items)::16, 1, 1>> <> :binary.list_to_bin(offsets) <> Enum.join(items)
      end

      # Offsets are written with five bytes, so the size doesn't depend on them.
      build = fn charset, encoding, glyphs ->
        top = <<29, charset::32, 15, 29, encoding::32, 16, 29, glyphs::32, 17>>
        <<1, 0, 4, 1>> <> index.(["Font"]) <> index.([top]) <> index.(["gamma"]) <> <<0::16>>
      end

      start = byte_size(build.(0, 0, 0))
      # Glyph 1 is the first name of the font's own, drawn by code 65.
      font = build.(start, start + 3, start + 6) <> <<0, 391::16, 0, 1, 65>> <> index.(["", ""])

      assert Cff.encoding(font) == [{65, "gamma"}]
      assert Cff.encoding(binary_part(font, 0, 30)) == nil
    end

    test "encrypted files open when they need no password" do
      for name <- ~w(rc4_40 rc4_128 aes_128 aes_256_r5 aes_256) do
        assert fixture("encrypted_#{name}.pdf") == "Encrypted, but no password needed."
      end

      path = "test/fixtures/encrypted_password.pdf"
      assert {:error, %{reason: :encrypted}} = Undoc.convert_file(path)
    end

    test "files with a password open with that of the user or of the owner" do
      for name <- ~w(rc4_40 aes_128 aes_256), path = "test/fixtures/password_#{name}.pdf" do
        for password <- ["ségreto", "padrone"] do
          assert Undoc.convert_file!(path, password: password) =~ "Encrypted"
        end

        assert {:error, %{reason: :encrypted}} = Undoc.convert_file(path)
        assert {:error, %{reason: :encrypted}} = Undoc.convert_file(path, password: "no")
      end
    end

    test "Chinese, Japanese and Korean fonts that rely on a known encoding" do
      for {encoding, ordering, codes, text} <- [
            {"90ms-RKSJ-H", "Japan1", "93FA967B8CEA20414243", "日本語 ABC"},
            {"H", "Japan1", "467C4B5C386C", "日本語"},
            {"EUC-H", "Japan1", "C6FCCBDCB8EC", "日本語"},
            {"Identity-H", "Japan1", "0cd40e8a", "日本"},
            {"UniGB-UCS2-H", "GB1", "4E2D6587", "中文"},
            {"GBK-EUC-H", "GB1", "D6D0CEC4", "中文"},
            {"ETen-B5-H", "CNS1", "A4A4A4E5", "中文"},
            {"KSCms-UHC-H", "Korea1", "C7D1B1B9", "한국"}
          ] do
        font =
          "<< /Type /Font /Subtype /Type0 /BaseFont /X /Encoding /#{encoding} /DescendantFonts [<< " <>
            "/CIDSystemInfo << /Ordering (#{ordering}) >> /W [231 632 500] >>] >>"

        assert Undoc.convert!(pdf_page("BT /F1 12 Tf 50 700 Td <#{codes}> Tj ET", font)) == text
      end
    end

    test "a bold line right above a paragraph is a title, a label isn't" do
      page = fn below ->
        lines =
          for {line, i} <- Enum.with_index(below), into: "", do: text(50, 687 - i * 13, line)

        page = pdf_page("BT /F2 10 Tf 50 700 Td (Purpose of form) Tj ET\n" <> lines)
        font = "/F2 << /Subtype /Type1 /BaseFont /Helvetica-Bold >>"
        Undoc.convert!(String.replace(page, "/F1 4 0 R", "/F1 4 0 R " <> font))
      end

      sentence = "This is a paragraph with enough words to be the text of a section."
      assert page.([sentence, sentence]) =~ ~r/\A#+ Purpose of form\n\nThis/
      assert page.(["12 Main Street", "Springfield"]) =~ ~r/\APurpose of form\n/
    end

    test "text outside the visible page is left out" do
      page = pdf_page(text(50, 700, "On the page") <> text(50, 900, "Printer's note"))
      cropped = String.replace(page, "/Type /Page ", "/Type /Page /MediaBox [0 0 600 800] ")
      assert Undoc.convert!(cropped) == "On the page"
    end

    test "a font file says what its codes draw" do
      header = "%!PS-AdobeFont\ndup 11 /alpha put\ndup 33 /arrowright put\ncurrentfile eexec"

      map = "1 beginbfchar <21> <0078> endbfchar"
      stream = &"#{&1} 0 obj << /Length #{byte_size(&2)} >> stream\n#{&2}\nendstream endobj\n"

      page = fn extra ->
        "BT /F1 12 Tf 50 700 Td (\\013!) Tj ET"
        |> pdf_page("<< /Subtype /Type1 /FontDescriptor << /FontFile 9 0 R >> #{extra} >>")
        |> String.replace("trailer", stream.(9, header) <> stream.(10, map) <> "trailer")
      end

      assert Undoc.convert!(page.("")) == "α→"
      # The map of the PDF comes first, and may leave codes out.
      assert Undoc.convert!(page.("/ToUnicode 10 0 R")) == "αx"
    end

    test "streams compressed the old way, with LZW and with runs" do
      lzw =
        Base.decode16!("80108A8201791862201C880A866100A0D06987C46211314C28D42022952020")

      for {filter, data} <- [
            LZWDecode: lzw,
            RunLengthDecode: <<30, "BT /F1 9 Tf (hihihihihihi) Tj ET", 128>>
          ] do
        page = pdf_page(data) |> String.replace("/Length", "/Filter /#{filter} /Length")
        assert Undoc.convert!(page) == "hihihihihihi"
      end

      # A long run, which takes codes that are not in the table yet.
      codes =
        <<256::9, for(n <- [97 | Enum.to_list(258..400)], into: <<>>, do: <<n::9>>)::bitstring,
          0::7>>

      decode = &Lzw.decode(codes, &1)
      assert decode.(100_000) == String.duplicate("a", div(144 * 145, 2))
      assert_raise Undoc.Error, fn -> decode.(1000) end
    end

    test "filters given by reference, and rows stored as differences" do
      content = String.pad_trailing(text(50, 700, "Predicted text"), 48)
      rows = for <<row::binary-size(8) <- content>>, do: :binary.bin_to_list(row)

      # Each row in another way, as PNG does.
      {data, _} =
        rows
        |> Enum.with_index()
        |> Enum.map_reduce(List.duplicate(0, 8), fn {row, i}, up ->
          kind = rem(i, 5)
          lefts = [0 | row]
          corners = [0 | up]

          bytes =
            for {x, a, b, c} <- Enum.zip([row, lefts, up, corners]) do
              paeth = Enum.min_by([a, b, c], &abs(a + b - c - &1))
              Integer.mod(x - elem({0, a, b, div(a + b, 2), paeth}, kind), 256)
            end

          {[kind | bytes], row}
        end)

      stream = data |> IO.iodata_to_binary() |> :zlib.compress()
      parms = "/DecodeParms << /Predictor 12 /Columns 8 >>"

      for filter <- ["/FlateDecode", "6 0 R", "[6 0 R]"] do
        assert Undoc.convert!(
                 pdf([
                   {1, "<< /Type /Catalog /Pages 2 0 R >>"},
                   {2, "<< /Kids [3 0 R] /Resources << /Font << /F1 4 0 R >> >> >>"},
                   {3, "<< /Type /Page /Parent 2 0 R /Contents 5 0 R >>"},
                   {4, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"},
                   {6, "/FlateDecode"},
                   {5,
                    "<< /Length #{byte_size(stream)} /Filter #{filter} #{parms} >>\nstream\n" <>
                      stream <> "\nendstream"}
                 ])
               ) == "Predicted text"
      end
    end

    test "Greek and Cyrillic letters by name" do
      names = "/Alpha /alpha /omicron /Epsilon /alphatonos /afii10017 /afii10097 /afii10071"
      font = "<< /Type /Font /Subtype /Type1 /Encoding << /Differences [65 #{names}] >> >>"
      assert Undoc.convert!(pdf_page(text(50, 700, "ABCDEFGH"), font)) == "ΑαοΕάАяё"
    end

    test "encrypted files and files without text are errors" do
      assert {:error, %{reason: :encrypted}} = Undoc.convert(pdf([], "/Encrypt 9 0 R"))
      assert {:error, %{reason: :no_text}} = Undoc.convert(pdf_page("0 0 m 9 9 l S"))
    end

    test "a page tree that loops ends" do
      loop = pdf([{1, "<< /Type /Catalog /Pages 2 0 R >>"}, {2, "<< /Kids [2 0 R] >>"}])
      assert {:error, %{reason: {:malformed, :no_pages}}} = Undoc.convert(loop)
    end
  end

  describe "right-to-left lines" do
    # One run per letter, from the left of the page, as most files draw them.
    defp visual(text) do
      for {letter, i} <- text |> String.graphemes() |> Enum.with_index(),
          letter != " ",
          do: %{text: letter, x: i * 10, y: 0, width: 10, size: 10}
    end

    test "letters are put in reading order" do
      assert Bidi.text(visual("םלוע םולש")) == "שלום עולם"
    end

    test "numbers and Latin words inside keep theirs" do
      assert Bidi.text(visual("Phoenix 3.5 השדח הסרג 2020 תנש")) ==
               "שנת 2020 גרסה חדשה Phoenix 3.5"

      assert Bidi.text(visual("The word םולש is a greeting")) ==
               "The word שלום is a greeting"

      assert Bidi.text(visual("The words הסרג 2020 תנש in a title")) ==
               "The words שנת 2020 גרסה in a title"
    end

    test "Arabic shapes become letters, and marks follow theirs" do
      assert Bidi.text(visual("ﻡﻼﺳ")) == "سلام"

      mark = %{text: "\u05B8", x: 12, width: 0, size: 10}
      assert Bidi.text([mark | visual("בא")]) == "א\u05B8ב"
    end

    test "brackets open and close, however the file gives them" do
      assert Bidi.text(visual("בוט (םולש) רקוב")) == "בוקר (שלום) טוב"
      assert Bidi.text(visual("בוט )םולש( רקוב")) == "בוקר (שלום) טוב"

      # One that closes in the next line goes by the lines before it.
      next = for run <- visual("םולש( רקוב"), do: %{run | y: 20}
      {_, votes} = Bidi.brackets(visual("בוט )םולש( רקוב"), %{})
      {runs, _} = Bidi.brackets(visual("[)A/70( םולש]") ++ next, votes)
      %{0 => one, 20 => two} = Enum.group_by(runs, & &1.y)
      assert Bidi.text(one) == "[שלום (A/70)]"
      assert Bidi.text(two) == "בוקר (שלום"

      # Notes drawn the other way.
      assert Bidi.text(visual("(ג) בוט )1(םולש")) == "שלום(1) טוב (ג)"
    end

    test "Persian: joiners inside words, digits and letters" do
      # "می‌خوانم", with a space drawn over the letter before the joiner.
      runs = [%{text: " ", x: 60, y: 0, width: 3, size: 10} | visual("مناوخ یم")]
      runs = for run <- runs, do: if(run.x >= 60, do: %{run | x: run.x - 10}, else: run)
      line = runs |> Bidi.non_joiners() |> Bidi.text()
      assert Bidi.persian([line, "گچ پژوهش"]) == ["می\u200Cخوانم", "گچ پژوهش"]
      assert Bidi.persian([line, "في إلى على"]) == ["میخوانم", "في إلى على"]

      assert Bidi.text(visual("تسا ١٢،۵٠٠ تمیق")) == "قیمت ١٢،۵٠٠ است"
      assert Bidi.persian(["قیمت گچ ١٢،۵٠٠ است", "ھر ٣"]) == ["قیمت گچ ۱۲٬۵۰۰ است", "هر ۳"]
      # Arabic and Urdu keep theirs.
      assert Bidi.persian(["في ١٢ إلى"]) == ["في ١٢ إلى"]
      assert Bidi.persian(["یہ ھے ٣ کتابیں"]) == ["یہ ھے ٣ کتابیں"]
    end
  end

  test "pages" do
    kids = fn content ->
      pdf([
        {1, "<< /Type /Catalog /Pages 2 0 R >>"},
        {2, "<< /Kids [3 0 R 6 0 R 3 0 R] /Resources << /Font << /F1 4 0 R >> >> >>"},
        {3, "<< /Type /Page /Contents 5 0 R >>"},
        {4, "<< /Subtype /Type1 /BaseFont /Helvetica >>"},
        {5, "<< /Length #{byte_size(content)} >>\nstream\n#{content}\nendstream"},
        {6, "<< /Type /Page >>"}
      ])
    end

    assert Undoc.convert_pages(kids.("BT /F1 9 Tf (hi) Tj ET")) == {:ok, ["hi", "", "hi"]}

    slides = File.read!("test/fixtures/test.pptx")
    assert {:ok, [_, "<!-- Slide number: 2 -->" <> _, _, _, _, _]} = Undoc.convert_pages(slides)
    assert Undoc.convert_pages("text") == {:ok, ["text"]}
    assert {:error, %{reason: :no_text}} = Undoc.convert_pages(kids.(""))
  end

  test "the format is told from the start of the file" do
    assert Undoc.convert!("PKI is about keys") == "PKI is about keys"
    assert Undoc.convert!("\r\n" <> pdf_page("BT /F1 9 Tf (hi) Tj ET")) == "hi"

    for start <- [
          ~s(<?xml version="1.0"?>\n<!DOCTYPE html>),
          "<!-- saved -->\n",
          "<!DOCTYPE html>"
        ],
        do: assert(Undoc.convert!(start <> "<html><body><h1>T</h1></body></html>") == "# T")
  end

  test "csv" do
    assert Undoc.convert!(~s(a;b\r\n"x;""1""\n2";y,z\r\n), format: :csv) ==
             ~s(| a | b |\n| --- | --- |\n| x;"1" 2 | y,z |)

    assert Undoc.convert!("", format: :csv) == ""
    assert Undoc.convert!("a,b\r1,2\r", format: :csv) == "| a | b |\n| --- | --- |\n| 1 | 2 |"
  end

  test "the separator of a csv is not one inside a name" do
    csv = &Undoc.convert!(&1, format: :csv)
    assert csv.(~s("Name, first, last";qty\nx;2)) =~ "| x | 2 |"
    assert csv.("City, State, Zip\tqty\nRome\t2") =~ "| Rome | 2 |"
  end

  test "the categories of a chart can be in groups" do
    points = fn list -> for {i, v} <- list, do: ~s(<c:pt idx="#{i}"><c:v>#{v}</c:v></c:pt>) end

    chart =
      ~s(<c:chartSpace xmlns:c="c"><c:ser><c:cat><c:multiLvlStrRef><c:multiLvlStrCache>) <>
        "<c:lvl>#{points.([{0, "Q1"}, {1, "Q2"}, {2, "Q1"}, {3, "Q2"}])}</c:lvl>" <>
        "<c:lvl>#{points.([{0, "2023"}, {2, "2024"}])}</c:lvl>" <>
        "</c:multiLvlStrCache></c:multiLvlStrRef></c:cat>" <>
        "<c:val>#{points.([{0, 1}, {1, 2}, {2, 3}, {3, 4}])}</c:val></c:ser></c:chartSpace>"

    frame =
      ~s(<p:graphicFrame><a:graphic><a:graphicData><c:chart r:id="c1"/></a:graphicData></a:graphic></p:graphicFrame>)

    pptx =
      zip([
        {"ppt/presentation.xml",
         ~s(<p:presentation xmlns:p="p" xmlns:r="r"><p:sldIdLst><p:sldId r:id="s1"/></p:sldIdLst></p:presentation>)},
        {"ppt/_rels/presentation.xml.rels",
         ~s(<Relationships><Relationship Id="s1" Type="slide" Target="s.xml"/></Relationships>)},
        {"ppt/s.xml",
         ~s(<p:sld xmlns:p="p" xmlns:a="a" xmlns:c="c" xmlns:r="r"><p:cSld><p:spTree>#{frame}</p:spTree></p:cSld></p:sld>)},
        {"ppt/_rels/s.xml.rels",
         ~s(<Relationships><Relationship Id="c1" Type="chart" Target="c.xml"/></Relationships>)},
        {"ppt/c.xml", chart}
      ])

    markdown = Undoc.convert!(pptx)

    for row <- ["2023 Q1 | 1", "2023 Q2 | 2", "2024 Q1 | 3", "2024 Q2 | 4"],
        do: assert(markdown =~ row)
  end

  test "backticks in the code of a notebook don't end it" do
    cell = %{cell_type: "code", source: "a = 1\n```\nb"}

    assert Undoc.convert!(JSON.encode!(%{nbformat: 4, metadata: %{}, cells: [cell]})) ==
             "````python\na = 1\n```\nb\n````"
  end

  test "rss and atom" do
    rss = """
    <?xml version="1.0"?><rss xmlns:media="m"><channel><title>Blog</title><item><media:title>no</media:title>
    <title>Post</title><pubDate>Mon</pubDate><description>&lt;b&gt;Hi&lt;/b&gt;</description></item></channel></rss>
    """

    assert Undoc.convert!(rss) == "# Blog\n\n## Post\n\nPublished on: Mon\n\n**Hi**"

    atom =
      ~s(<feed xmlns="http://www.w3.org/2005/Atom"><title>F</title><entry><title>E</title><content type="xhtml"><div><p>x</p></div></content></entry></feed>)

    assert Undoc.convert!(atom) == "# F\n\n## E\n\nx"
  end

  test "text encodings" do
    assert Undoc.convert!("caf\xE9") == "café"
    assert Undoc.convert!("\uFEFFcafé") == "café"

    assert Undoc.convert!(
             <<0xFF, 0xFE>> <> :unicode.characters_to_binary("café", :utf8, {:utf16, :little})
           ) == "café"
  end

  test "half a character in UTF-16 takes only itself away" do
    bytes = <<0xFF, 0xFE, "a", 0, 0x00, 0xD8, "c", 0, "d", 0>>
    assert Undoc.convert!(bytes) == "a\uFFFDcd"
  end

  test "dates of mails, with and without seconds and zone" do
    for {date, time} <- [
          {"Wed, 31 Jan 2024 09:30 GMT", ~U[2024-01-31 09:30:00Z]},
          {"Wed, 31 Jan 2024 9:30:00 +0100", ~U[2024-01-31 08:30:00Z]},
          {"31 Jan 2024 09:30 +0100", ~U[2024-01-31 08:30:00Z]}
        ] do
      mail = "From: a@b.c\nSubject: Hi\nDate: #{date}\n\nText"
      assert {:ok, %{created_at: ^time}} = Undoc.metadata(mail, format: :eml)
    end
  end

  test "text in other charsets" do
    assert Undoc.convert!(<<0x93, "hi", 0x94, " ", 0x80, "5">>) == "“hi” €5"

    for {charset, bytes, text} <- [
          {"windows-1251", "CFF0E8E2E5F2", "Привет"},
          {"Shift_JIS", "93FA967B8CEA20B1", "日本語 ｱ"},
          {"euc-jp", "C6FCCBDCB8EC", "日本語"},
          {"gb2312", "D6D0CEC4", "中文"},
          {"big5", "A4A4A4E5", "中文"},
          {"euc-kr", "C7D1B1B9", "한국"}
        ] do
      bytes = Base.decode16!(bytes)
      assert Undoc.convert!(bytes, charset: charset) == text

      page = ~s(<html><head><meta charset="#{charset}"></head><body>#{bytes}</body></html>)
      assert Undoc.convert!(page) == text
    end

    # A name that means nothing is no reason to fail.
    page = ~s(<html><head><meta charset="windows-xyz"></head><body>caf\xE9</body></html>)
    assert Undoc.convert!(page) == "café"

    # Its escape sequences give it away.
    assert Undoc.convert!("\e$BF|K\\8l\e(B ok") == "日本語 ok"
    # Unicode doesn't need the option, and the option doesn't spoil it.
    assert Undoc.convert!("café", charset: "windows-1251") == "café"

    feed =
      ~s(<?xml version="1.0" encoding="windows-1251"?><rss><channel><title>\xCF\xF0</title></channel></rss>)

    assert Undoc.convert!(feed) == "# Пр"

    assert_raise ArgumentError, ~r/unknown charset/, fn -> Undoc.convert("a", charset: "nope") end
  end

  describe "untrusted input" do
    test "zip entries are converted, nested archives and unknown files are left out" do
      files = [
        {"a.csv", "x,y"},
        {"in.zip", zip([{"b.txt", "no"}])},
        {"c.bin", <<0, 1, 255>>},
        {"d.txt", "yes"}
      ]

      assert Undoc.convert!(zip(files)) ==
               "## File: a.csv\n\n| x | y |\n| --- | --- |\n\n## File: d.txt\n\nyes"
    end

    test "zip bombs, honest or not, stop at the limit" do
      bomb = zip([{"a.txt", String.duplicate("0", 5_000_000)}])
      assert {:error, %{reason: :too_large}} = Undoc.convert(bomb, max_size: 1_000_000)

      # The same archive claiming that its entry is 10 bytes long.
      liar = :binary.replace(bomb, <<5_000_000::little-32>>, <<10::little-32>>, [:global])

      assert_raise Undoc.Error, ~r/max_size/, fn ->
        liar |> Undoc.Zip.open(Undoc.Budget.new(1000)) |> Undoc.Zip.read("a.txt")
      end
    end

    test "the limit counts parts each time they are read, and files inside files together" do
      chapter = String.duplicate("<p>hello</p>", 1000)

      book = fn times ->
        zip([
          {"META-INF/container.xml", ~s(<container><rootfile full-path="b.opf"/></container>)},
          {"b.opf",
           ~s(<package><item id="c" href="c.html"/>#{String.duplicate(~s(<itemref idref="c"/>), times)}</package>)},
          {"c.html", chapter}
        ])
      end

      assert {:ok, _} = Undoc.convert(book.(2), max_size: 100_000)
      assert {:error, %{reason: :too_large}} = Undoc.convert(book.(20), max_size: 100_000)

      books = zip(for i <- 1..20, do: {"#{i}.epub", book.(1)})
      assert {:error, %{reason: :too_large}} = Undoc.convert(books, max_size: 100_000)

      # A stream that is large in the middle and empty at the end.
      data = :zlib.compress(String.duplicate(<<0>>, 50_000))
      form = "20 0 obj << /Subtype /Form /Filter [/Fl /Fl] /Length #{byte_size(data)} >> stream\n"

      page =
        String.duplicate("/F Do ", 20)
        |> pdf_page()
        |> String.replace("/Font <<", "/XObject << /F 20 0 R >> /Font <<")
        |> String.replace("trailer", form <> data <> "\nendstream endobj\ntrailer")

      assert {:error, %{reason: :no_text}} = Undoc.convert(page)
      assert {:error, %{reason: :too_large}} = Undoc.convert(page, max_size: 100_000)
    end

    @tag timeout: 20_000
    test "small tables that ask for millions of cells" do
      many = &String.duplicate(&1, 20_000)

      csv = Undoc.convert!(many.(",") <> "\n" <> many.("a\n"), format: :csv)
      assert byte_size(csv) < 1_000_000
      assert Undoc.convert!("a,b,c\nd", format: :csv) =~ "\n| d |  |  |"

      row = &"<tr>#{&1}</tr>"
      wide = row.(String.duplicate("<td colspan=100 rowspan=100>a</td>", 500))
      html = "<table>#{wide}#{many.(row.("<td>b</td>"))}</table>"
      assert byte_size(Undoc.convert!(html, format: :html)) < 100 * byte_size(html)

      sheet = fn strings, rows ->
        zip([
          {"xl/workbook.xml",
           ~s(<workbook><sheets><sheet name="S" r:id="a"/></sheets></workbook>)},
          {"xl/_rels/workbook.xml.rels",
           ~s(<Relationships><Relationship Id="a" Type="worksheet" Target="s.xml"/></Relationships>)},
          {"xl/sharedStrings.xml", "<sst>#{strings}</sst>"},
          {"xl/s.xml", "<worksheet><sheetData>#{rows}</sheetData></worksheet>"}
        ])
      end

      column = fn n -> for <<c <- Integer.to_string(n)>>, into: "", do: <<c - ?0 + ?A>> end
      cell = &~s(<row><c r="#{column.(&1)}" t="s"><v>0</v></c></row>)

      diagonal = for n <- 100_000..120_000, into: "", do: cell.(n)

      assert {:error, %{reason: :too_large}} =
               Undoc.convert(sheet.("<si><t>a</t></si>", diagonal))

      long = "<si><t>#{many.("long ")}</t></si>"
      assert {:error, %{reason: :too_large}} = Undoc.convert(sheet.(long, many.(cell.(1))))
    end

    @tag timeout: 20_000
    test "a table in a text that repeats its cells" do
      cell =
        ~s(<table:table-cell table:number-columns-repeated="100"><text:p>#{String.duplicate("x", 5000)}</text:p></table:table-cell>)

      row = ~s(<table:table-row table:number-rows-repeated="100">#{cell}</table:table-row>)

      odt =
        zip([
          {"mimetype", "application/vnd.oasis.opendocument.text"},
          {"content.xml",
           ~s(<office:document-content xmlns:office="o" xmlns:table="t" xmlns:text="x"><office:body><office:text>) <>
             "<table:table>#{row}</table:table></office:text></office:body></office:document-content>"}
        ])

      assert {:error, %{reason: :too_large}} = Undoc.convert(odt, max_size: 1_000_000)
    end

    test "many bold pieces in a row, and a paragraph over many pages" do
      runs = String.duplicate("<w:r><w:rPr><w:b/></w:rPr><w:t>a</w:t></w:r>", 60_000)
      pages = List.duplicate(String.duplicate("word ", 80) <> "end", 4_000)

      {time, _} =
        :timer.tc(fn ->
          assert "**aaa" <> _ = Undoc.convert!(docx("<w:p>#{runs}</w:p>"))
          assert [%{pages: 1.._//1} | _] = Undoc.chunks(pages)
        end)

      # They took 20 and 100 seconds.
      assert time < 10_000_000
    end

    test "elements inside each other thousands of times" do
      many = &String.duplicate(&1, 20_000)

      html = Undoc.convert!(many.("<ul><li>a"), format: :html)
      assert html =~ "* a\n  * a\n    * a"
      assert length(String.split(html, "a")) == 20_001
      assert byte_size(html) < 1_000_000

      assert Undoc.convert!("<ol start=1#{many.("0")}><li>a</li></ol>", format: :html) == "1. a"
      assert {:error, _} = Undoc.convert(docx(many.("<w:ins>") <> many.("</w:ins>")))

      # A list that goes down a level in each item, and one list for each item.
      item =
        &~s(<w:p><w:pPr><w:numPr><w:ilvl w:val="#{&1}"/><w:numId w:val="#{&2}"/></w:numPr></w:pPr><w:r><w:t>a</w:t></w:r></w:p>)

      body = Enum.map_join(1..20_000, &(item.(&1, 1) <> item.(0, &1)))
      assert byte_size(Undoc.convert!(docx(body))) < 1_000_000
    end

    test "a damaged file in an archive is left out" do
      archive = zip([{"a.txt", "hello"}, {"b.txt", "world"}])
      {at, _} = :binary.match(archive, "world")
      {header, _} = archive |> binary_part(0, at) |> :binary.matches("PK") |> List.last()
      <<before::binary-size(^header), _, rest::binary>> = archive
      assert Undoc.convert!(before <> "X" <> rest) == "## File: a.txt\n\nhello"
    end

    test "a compressed pdf stream stops at the limit" do
      data = :zlib.compress(String.duplicate(" ", 5_000_000))
      page = pdf_page(data) |> String.replace("/Length", "/Filter /FlateDecode /Length")
      assert {:error, %{reason: :too_large}} = Undoc.convert(page, max_size: 1_000_000)
    end

    test "the limit is for all the streams of a pdf together" do
      form = fn number, next ->
        draw = String.duplicate("/F Do ", 10)

        "#{number} 0 obj << /Subtype /Form /Resources << /XObject << /F #{next} 0 R >> >> " <>
          "/Length #{byte_size(draw)} >> stream\n#{draw}\nendstream endobj\n"
      end

      # Each form draws the next one ten times.
      forms = Enum.map_join(20..22, &form.(&1, &1 + 1)) <> form.(23, 99)

      page =
        "/F Do"
        |> pdf_page()
        |> String.replace("/Font <<", "/XObject << /F 20 0 R >> /Font <<")
        |> String.replace("trailer", forms <> "trailer")

      assert {:error, %{reason: :no_text}} = Undoc.convert(page)
      assert {:error, %{reason: :too_large}} = Undoc.convert(page, max_size: 10_000)
    end

    # Each of these took minutes, or more memory than a computer has.
    @tag timeout: 10_000
    test "small pdfs that ask for a lot of work" do
      # A page tree where each level names the next one twice.
      tree = for n <- 10..60, do: {n, "<< /Kids [#{n + 1} 0 R #{n + 1} 0 R] >>"}
      tree = pdf([{1, "<< /Type /Catalog /Pages 10 0 R >>"} | tree] ++ [{61, "<< >>"}])
      assert {:error, %{reason: :no_text}} = Undoc.convert(tree)

      # Objects in a comment, trailers in trailers, and numbers of many digits.
      for junk <- ["%1 0 obj 1 ", "trailer<<", "1"] do
        many = String.duplicate(junk, 200_000)
        assert Undoc.convert!(pdf_page(text(50, 700, "hi")) <> "\n9 0 obj " <> many) == "hi"
      end

      # Compressed objects that are all the same one.
      head = Enum.map_join(1000..5000, " ", &"#{&1} 0") <> " "
      data = head <> "[" <> String.duplicate("1 ", 100_000) <> "]"
      stream = "<< /Type /ObjStm /N 9 /First #{byte_size(head)} >> stream\n#{data}\nendstream"
      page = String.replace(pdf_page(text(50, 700, "hi")), "trailer", "9 0 obj #{stream} trailer")
      assert Undoc.convert!(page) == "hi"

      # Ranges of codes, in the map to Unicode and in the widths.
      map = "beginbfrange #{String.duplicate("<0000> <FFFF> <0041> ", 5000)} endbfrange"
      widths = String.duplicate("0 65535 500 ", 5000)

      font =
        "<< /Subtype /Type0 /ToUnicode 9 0 R /DescendantFonts [<< /W [#{widths}] >>] >> endobj " <>
          "9 0 obj << >> stream\n#{map}\nendstream"

      assert Undoc.convert!(pdf_page("BT /F1 10 Tf <00000001> Tj ET", font)) == "AB"
    end

    @tag timeout: 15_000
    test "a limit on the memory of the process holds for the pages of a pdf" do
      content = "BT /F1 1 Tf #{String.duplicate("1 1 Td (1) Tj ", 200_000)} ET"
      binary = pdf_page(content)

      convert = fn limit ->
        {_, ref} =
          spawn_monitor(fn ->
            Process.flag(:max_heap_size, %{size: limit, kill: true, error_logger: false})
            exit({:done, elem(Undoc.convert(binary, max_size: 10_000_000), 0)})
          end)

        assert_receive {:DOWN, ^ref, _, _, reason}, 30_000
        reason
      end

      assert convert.(4_000_000) == :killed
    end

    test "pages laid out to be slow" do
      cell = fn {column, line} -> text(column * 30, 90_000 - line * 12, "ab1") end

      # A table with a diagonal of cells, and one with lines around none of them.
      diagonal = for i <- 0..3000, column <- 0..2, into: "", do: cell.({i * 3 + column, i})
      assert "ab1 ab1 ab1\n" <> _ = Undoc.convert!(pdf_page(diagonal))

      lines =
        for i <- 0..700, into: "0 0 m 7000 0 l S 0 0 m 0 7000 l S\n" do
          "#{i * 10} 0 m #{i * 10} 1 l S 0 #{i * 10} m 1 #{i * 10} l S\n"
        end

      cells = for i <- 0..4000, into: "", do: text(6000 + rem(i, 90) * 10, 100 + i, "a")
      assert Undoc.convert!(pdf_page(lines <> cells)) =~ "a"

      # A long word, and vowel signs over as many letters.
      word = "BT /F1 10 Tf 0 90 Td (#{String.duplicate("a", 60_000)}) Tj ET\n"
      split = text(0, 50, "well-") <> text(0, 38, "known")
      assert Undoc.convert!(pdf_page(word <> split)) =~ ~r/a\n\nwellknown\z/

      letters = visual(String.duplicate("א", 10_000))
      assert byte_size(Bidi.text(letters ++ Enum.map(letters, &%{&1 | text: "\u05B8"}))) == 40_000
    end

    test "entities are not expanded" do
      body = "<w:p><w:r><w:t>&e;</w:t></w:r></w:p>"

      xml =
        ~s(<!DOCTYPE d [<!ENTITY e SYSTEM "file:///etc/passwd">]><d><w:body>#{body}</w:body></d>)

      assert {:error, %{reason: {:malformed, _}}} =
               Undoc.convert(zip([{"word/document.xml", xml}]))
    end

    test "damaged files return errors, never raise" do
      :rand.seed(:exsss, {1, 2, 3})

      for name <- ~w(test.docx test.xlsx test.epub test.pdf movie-theater-booking-2024.pdf) do
        binary = File.read!(Path.join("test/fixtures", name))

        for _ <- 1..20 do
          at = :rand.uniform(byte_size(binary)) - 1
          <<head::binary-size(^at), _, tail::binary>> = binary
          assert {tag, _} = Undoc.convert(head <> <<:rand.uniform(255)>> <> tail)
          assert tag in [:ok, :error]
          assert {tag, _} = Undoc.convert(head)
          assert tag in [:ok, :error]
        end
      end
    end

    @tag timeout: 10_000
    test "long runs of spaces and of comments" do
      spaces = String.duplicate(" ", 200_000)
      assert Undoc.convert!("<pre>a#{spaces}b</pre>", format: :html) == "```\na#{spaces}b\n```"
      assert Undoc.convert!(~s("a#{spaces}b\nc"), format: :csv) =~ "b c |"
      comments = String.duplicate("<!---->", 142)
      assert Undoc.convert!(comments <> "x") == comments <> "x"
    end

    test "missing and unsupported files" do
      assert {:error, %{reason: :enoent} = error} = Undoc.convert_file("nope.pdf")
      assert Exception.message(error) =~ "no such file"
      assert {:error, %{reason: :unsupported_format}} = Undoc.convert(<<0, 1, 2, 255>>)
    end
  end
end
