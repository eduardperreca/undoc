defmodule Undoc.RtfTest do
  use ExUnit.Case, async: true

  defp rtf(body), do: Undoc.convert!("{\\rtf1\\ansi\\ansicpg1252\\deff0 #{body}}")

  test "paragraphs, formats, headings and links" do
    styles = "{\\stylesheet{\\ql Normal;}{\\s1\\b heading 1;}{\\s2\\outlinelevel1 Kapitel;}}"

    assert rtf("""
           {\\fonttbl{\\f0 Arial;}}{\\colortbl;\\red0\\green0\\blue0;}#{styles}{\\*\\generator Any;}
           {\\header On every page\\par}
           \\pard\\s1\\b Title\\b0\\par
           \\pard\\s2 Part\\par
           \\pard\\plain Some {\\b bo}{\\b ld} and {\\i italic}, {\\strike old}{\\v secret}\\line next\\par
           {\\field{\\*\\fldinst HYPERLINK "https://a.org/x" \\\\t "_blank"}{\\fldrslt {\\ul a {\\b site}}}}\\par
           {\\field{\\*\\fldinst HYPERLINK \\\\l "part"}{\\fldrslt Part}}: 10 \\{a\\}\\par
           """) ==
             "# Title\n\n## Part\n\nSome **bold** and *italic*, ~~old~~\nnext\n\n" <>
               "[a **site**](https://a.org/x)\n\nPart: 10 {a}"
  end

  test "characters" do
    fonts = "{\\fonttbl{\\f0\\fcharset0 A;}{\\f1\\fcharset204 B;}{\\f2\\fcharset128 C;}}"

    assert rtf("#{fonts}caf\\'e9 {\\f1 \\'cf\\'f0\\'e8} {\\f2 \\'83A\\'93\\'fa}") == "café При ア日"
    # What follows \\u is for programs that can't read it, as many bytes as \\uc says.
    assert rtf("\\u8364? {\\uc2\\u233\\'c3\\'a9e} \\uc0\\u-10179\\u-8704 \\emdash  \\u-3913") ==
             "€ ée 😀— ·"

    assert Undoc.convert!("{\\rtf1\\ansicpg1251 \\'cf\\'f0\\'e8}") == "При"
    assert Undoc.convert!("{\\rtf1 \\'cf\\'f0\\'e8}", charset: "windows-1251") == "При"
  end

  test "the font Symbol has Greek letters in the place of others" do
    fonts = "{\\fonttbl{\\f0 Arial;}{\\f3\\fcharset2\\fprq2{\\*\\panose 05}Symbol;}}"

    assert rtf("#{fonts}15 {\\f3 m}g m, {\\f3\\'b3} 5, {\\f3\\u-3987\\'6d}g, {\\f3\\u956 ?}g") ==
             "15 μg m, ≥ 5, μg, μg"
  end

  test "lists" do
    list = fn formats, id ->
      levels =
        for f <- formats, do: "{\\listlevel\\levelnfc#{f}{\\leveltext\\'01-;}{\\levelnumbers;}}"

      "{\\list#{levels}{\\listname ;}\\listid#{id}}"
    end

    tables =
      "{\\*\\listtable#{list.([0, 23], 7)}#{list.([23], 8)}}" <>
        "{\\*\\listoverridetable{\\listoverride\\listid7\\ls1}{\\listoverride\\listid8\\ls2}}"

    item = &"\\pard\\ls#{&1}\\ilvl#{&2}{\\listtext 9.\\tab}#{&3}\\par\n"

    assert rtf(
             tables <>
               item.(1, 0, "a") <> item.(1, 1, "b") <> item.(1, 0, "c") <> item.(2, 0, "d")
           ) ==
             "1. a\n   * b\n2. c\n\n* d"

    old = &"\\pard{\\pntext x\\tab}{\\*\\pn\\pnlvl#{&1}{\\pntxtb x}}a\\par b\\par "

    assert rtf(old.("body\\pndec") <> "\\pard c\\par " <> old.("blt")) ==
             "1. a\n2. b\n\nc\n\n* a\n* b"
  end

  test "tables, with merged cells and rows out of line" do
    row = fn cells ->
      edges = for {edge, _} <- cells, do: "\\cellx#{edge}"
      text = for {_, text} <- cells, do: "\\pard\\intbl #{text}\\cell"
      "\\trowd#{edges}#{text}\\row\n"
    end

    assert rtf(
             "Before\\par " <>
               row.([{1000, "Item"}, {3000, "Prices"}]) <>
               row.([{1010, "a|b"}, {2000, "1\\par 2"}, {2990, "3"}]) <> "\\pard After\\par"
           ) ==
             "Before\n\n| Item | Prices |  |\n| --- | --- | --- |\n| a\\|b | 1 2 | 3 |\n\nAfter"

    # The second row has no edges of its own, and the third merges its cells.
    merged = "\\trowd\\clmgf\\cellx1000\\clmrg\\cellx2000\\pard\\intbl z\\cell\\cell\\row"

    assert rtf(row.([{1000, "a"}, {2000, "b"}]) <> "\\pard\\intbl c\\cell d\\cell\\row" <> merged) ==
             "| a | b |\n| --- | --- |\n| c | d |\n| z |  |"

    assert rtf(
             "\\trowd\\cellx9\\pard\\intbl\\itap2 in\\nestcell side{\\nonesttables no}\\nestcell" <>
               "{\\*\\nesttableprops\\trowd\\cellx1\\cellx2\\nestrow}\\pard\\intbl out\\cell\\row"
           ) ==
             "| in side out |\n| --- |"
  end

  test "notes and text boxes have text of their own" do
    assert rtf(
             "One{\\super\\chftn}{\\footnote\\pard {\\super\\chftn} First\\par more} two{\\footnote B}.\\par"
           ) ==
             "One[^1] two[^2].\n\n[^1]: First\n    \n    more\n\n[^2]: B"

    assert rtf(
             "Be{\\shp{\\*\\shpinst{\\sp{\\sn name}{\\sv value}}{\\shptxt \\pard In a box\\par}}" <>
               "{\\shprslt In a box}}side\\par"
           ) == "In a box\n\nBeside"
  end

  test "pictures and other data are left out" do
    assert rtf("a{\\pict\\pngblip 89504e}{\\pict\\bin3 }}}}{\\*\\new{x}\\'41}b") == "ab"
  end

  test "metadata" do
    info =
      "{\\info{\\title Caf\\'e9}{\\author Ada}{\\subject no}{\\creatim\\yr2024\\mo1\\dy31\\hr9\\min30}{\\revtim\\yr2024\\mo13}}"

    assert Undoc.metadata("{\\rtf1\\ansi#{info}Text}") ==
             {:ok,
              %{
                title: "Café",
                author: "Ada",
                created_at: ~U[2024-01-31 09:30:00Z],
                modified_at: nil
              }}

    assert rtf(info <> "Text") == "Text"
  end

  test "metadata with formats, symbols, and the same text for old programs" do
    title = fn info ->
      Undoc.metadata("{\\rtf1{\\info#{info}}x}") |> elem(1) |> Map.get(:title)
    end

    assert title.("{\\title\\f0 Report}") == "Report"
    assert title.("{\\title{\\ltrch\\fcs0 Ada\\rquote s}}") == "Ada’s"
    both = "{\\upr{\\title ??}{\\*\\ud\\uc0{\\title \\u1055\\u1088}}}"
    assert title.(both) == "Пр"
    assert rtf("a {\\upr{??}{\\*\\ud\\uc0{\\u1055\\u1088}}} b") == "a Пр b"
  end

  test "old lists start again, or go on" do
    pn = "\\pard{\\*\\pn\\pnlvlbody\\pndec}"
    assert rtf("#{pn}a\\par b\\par\\pard Text\\par#{pn}c\\par") == "1. a\n2. b\n\nText\n\n1. c"

    # Word 95 says it all again for each paragraph.
    item = fn n, text ->
      "\\pard{\\pntext\\f0 #{n}.\\tab}{\\*\\pn\\pnlvlbody\\pndec}#{text}\\par"
    end

    assert rtf("#{item.(1, "a")}#{item.(2, "b")}\\pard Text\\par#{item.(3, "c")}") ==
             "1. a\n2. b\n\nText\n\n3. c"

    assert rtf("\\pard{\\*\\pn\\pnlvlblt}a{\\footnote\\pard Note}\\par b\\par") ==
             "* a[^1]\n* b\n\n[^1]: Note"
  end

  test "a file that ends in a row, and a box after a table" do
    row = "\\trowd\\cellx1000\\cellx2000\\pard\\intbl "
    assert Undoc.convert!("{\\rtf1 #{row}First\\par Second") =~ "First Second"
    assert Undoc.convert!("{\\rtf1 #{row}a\\cell b") == "| a | b |\n| --- | --- |"

    box = "{\\shp{\\*\\shpinst{\\shptxt Box\\par}}}"
    table = "| a | b |\n| --- | --- |\n| c | d |"
    rows = "#{row}a\\cell b\\cell\\row#{row}c\\cell d\\cell\\row"
    assert rtf("#{rows}\\pard Text#{box}\\par") == table <> "\n\nBox\n\nText"
    # In the first cell of a row.
    assert rtf("#{row}a\\cell b\\cell\\row#{row}#{box}\\cell d\\cell\\row") ==
             String.replace(table, "c", "Box")
  end

  test "the place in the page of a link" do
    field = ~S({\field{\*\fldinst HYPERLINK "https://a.org/doc" \\l "setup"}{\fldrslt Setup}})
    assert rtf(field) == "[Setup](https://a.org/doc#setup)"
  end

  @tag timeout: 20_000
  test "damaged files, and small ones that ask for a lot" do
    assert Undoc.convert!("{\\rtf1 a{\\b b{\\footnote c") == "a**b**[^1]\n\n[^1]: c"
    assert Undoc.convert!("{\\rtf1 a}} b\0\0") == "a"
    assert Undoc.convert!("{\\rtf1 a\\bin999999 b") == "a"
    assert Undoc.convert!("{\\rtf1 a\\u#{String.duplicate("9", 1_000_000)} b") =~ "a"

    many = &String.duplicate(&1, 100_000)
    assert Undoc.convert!("{\\rtf1 #{many.("{\\b ")}deep") == "**deep**"
    assert Undoc.convert!("{\\rtf1 #{many.("{\\b a}{\\i b}")}") |> byte_size() < 2_000_000

    wide =
      "{\\rtf1\\trowd#{for n <- 1..50_000, do: "\\cellx#{n * 200}"}#{many.("a\\cell\\row ")}}"

    assert byte_size(Undoc.convert!(wide)) < 10 * byte_size(wide)
    # One wide row above many that span all of it.
    edges = for n <- 1..200, do: "\\cellx#{n * 200}"

    wide =
      "{\\rtf1\\trowd#{edges}#{String.duplicate("a\\cell ", 200)}\\row\\trowd\\cellx40000 #{many.("a\\cell\\row ")}}"

    assert byte_size(Undoc.convert!(wide)) < 100 * byte_size(wide)
  end
end
