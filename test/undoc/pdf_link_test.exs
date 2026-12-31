defmodule Undoc.PdfLinkTest do
  use ExUnit.Case, async: true

  # A page with `links`, as {address, "/Rect [...]"}, and `text`, as {x, y, text}.
  defp page(text, links, extra \\ "", opts \\ []) do
    content =
      for {x, y, text} <- text, into: "", do: "BT /F1 10 Tf #{x} #{y} Td (#{text}) Tj ET\n"

    content = content <> extra

    annotations =
      for {url, area} <- links,
          do: "<< /Type /Annot /Subtype /Link #{area} /A << /S /URI /URI (#{url}) >> >>"

    objects = [
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Kids [3 0 R] /MediaBox [0 0 600 800] /Resources << /Font << /F1 4 0 R >> >> >>",
      "<< /Type /Page /Parent 2 0 R /Contents 5 0 R /Annots [#{annotations}] >>",
      # Every letter is 5 points wide.
      "<< /Type /Font /Subtype /Type1 /BaseFont /Courier /FirstChar 32 /LastChar 126 " <>
        "/Widths [#{String.duplicate("500 ", 95)}] >>",
      "<< /Length #{byte_size(content)} >>\nstream\n#{content}\nendstream"
    ]

    body = for {object, n} <- Enum.with_index(objects, 1), do: "#{n} 0 obj\n#{object}\nendobj\n"
    Undoc.convert!("%PDF-1.4\n#{body}trailer\n<< /Root 1 0 R >>", opts)
  end

  test "text in the area of a link" do
    assert page([{100, 700, "Read the guide (new) first."}], [
             {"https://a.org/x y(1)|2", "/Rect [144 698 171 710]"},
             {"javascript:alert(1)", "/Rect [100 698 121 710]"},
             {"https://a.org/nothing", "/Rect [100 98 121 110]"}
           ]) == "Read the [guide](https://a.org/x%20y%281%29%7C2) (new) first."
  end

  test "a link over two lines, with one area or one for each" do
    text = [{100, 700, "See the long"}, {100, 688, "guide there."}]
    both = "See the [long\nguide](https://a.org) there."

    assert page(text, [
             {"https://a.org", "/Rect [139 698 161 710]"},
             {"https://a.org", "/Rect [99 686 126 697]"}
           ]) == both

    quads = "139 710 161 710 139 698 161 698 99 697 126 697 99 686 126 686"

    assert page(text, [{"https://a.org", "/Rect [99 686 161 710] /QuadPoints [#{quads}]"}]) ==
             both
  end

  test "an address is written once, and whole" do
    text = [{100, 700, "At <https://a.org/some-"}, {100, 688, "page>, or a.org"}]

    assert page(text, [
             {"https://a.org/some-page", "/Rect [119 698 216 710]"},
             {"https://a.org/some-page", "/Rect [99 686 120 697]"},
             {"http://a.org/", "/Rect [144 686 176 697]"}
           ]) == "At <https://a.org/some-page>, or [a.org](http://a.org/)"
  end

  test "links in titles and tables don't change what they are" do
    title = "BT /F1 20 Tf 100 750 Td (Big title) Tj ET\n"
    body = for i <- 0..5, do: {100, 700 - 12 * i, "Text of the page that is long enough"}
    link = {"https://a.org", "/Rect [159 745 201 770]"}
    assert page(body, [link], title) =~ ~r/\A# Big \[title\]\(https:\/\/a.org\)\n\nText/

    cells = [["Name", "Site"], ["One", "here"], ["Two", "here"], ["Three", "there"]]

    text =
      for {row, i} <- Enum.with_index(cells),
          {cell, j} <- Enum.with_index(row),
          do: {100 + 100 * j, 700 - 20 * i, cell}

    lines =
      for(i <- 0..4, do: "100 #{715 - 20 * i} m 300 #{715 - 20 * i} l S\n") ++
        for(x <- [100, 195, 300], do: "#{x} 715 m #{x} 635 l S\n")

    links =
      for {url, y} <- [{"https://a.org/1", 680}, {"https://a.org/2", 660}],
          do: {url, "/Rect [199 #{y - 2} 221 #{y + 10}]"}

    assert page(text, links, IO.iodata_to_binary(lines)) ==
             "| Name | Site |\n| --- | --- |\n| One | [here](https://a.org/1) |\n" <>
               "| Two | [here](https://a.org/2) |\n| Three | there |"
  end

  test "in a table, the words of a link can be in other cells too" do
    row = fn y, texts -> for {x, t} <- Enum.zip([100, 200, 300], texts), do: {x, y, t} end

    text =
      row.(700, ["Report", "Site", "Pages"]) ++
        row.(686, ["First", "here", "12.5"]) ++
        row.(672, ["Report", "here", "17.5"]) ++ row.(658, ["Last", "here", "19.5"])

    assert page(text, [
             {"https://a.org/2", "/Rect [199 670 221 682]"},
             {"https://a.org/r", "/Rect [99 670 131 682]"}
           ]) ==
             "| Report | Site | Pages |\n| --- | --- | --- |\n| First | here | 12.5 |\n" <>
               "| [Report](https://a.org/r) | [here](https://a.org/2) | 17.5 |\n" <>
               "| Last | here | 19.5 |"
  end

  test "an encrypted file" do
    assert Undoc.convert_file!("test/fixtures/encrypted_link.pdf") ==
             "Read the [guide](https://a.org) first."
  end

  test "damaged areas, and too many" do
    odd = [
      "",
      "/Rect 5",
      "/Rect [1 2]",
      "/Rect [(a) 1 2 3]",
      "/Rect [0 0 600 800] /QuadPoints [1 2]"
    ]

    assert page([{100, 700, "Text"}], for(area <- odd, do: {"https://a.org", area})) ==
             "[Text](https://a.org)"

    # Text that goes in and out of a link writes its address each time.
    comb =
      for i <- 0..19,
          do:
            {"https://a.org/" <> String.duplicate("x", 1900),
             "/Rect [#{100 + 10 * i} 0 #{105 + 10 * i} 800]"}

    lines = for i <- 1..50, do: {100, 15 * i, String.duplicate("a1", 20)}
    assert_raise Undoc.Error, ~r/max_size/, fn -> page(lines, comb, "", max_size: 1_000_000) end

    many = for i <- 1..20_000, do: {"https://a.org/#{i}", "/Rect [0 0 1 1]"}
    assert page([{100, 700, "Text"}], many) == "Text"
  end
end
