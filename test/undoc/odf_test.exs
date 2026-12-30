defmodule Undoc.OdfTest do
  use ExUnit.Case, async: true

  defp zip(files) do
    {:ok, {_, binary}} =
      :zip.create(~c"t.zip", for({n, c} <- files, do: {to_charlist(n), c}), [:memory])

    binary
  end

  @prefixes for name <- ~w(office text table style fo draw svg xlink presentation xml),
                name != "xml",
                into: "",
                do: ~s( xmlns:#{name}="#{name}")

  defp odf(kind, body, opts \\ []) do
    mimetype = "application/vnd.oasis.opendocument.#{opts[:type] || kind}"

    content =
      "<office:document-content#{@prefixes}><office:automatic-styles>#{opts[:styles]}</office:automatic-styles>" <>
        "<office:body><office:#{kind}>#{body}</office:#{kind}></office:body></office:document-content>"

    zip([{"mimetype", mimetype}, {"content.xml", content} | opts[:files] || []])
  end

  test "headings, emphasis, links, notes and changes" do
    styles = """
    <style:style style:name="P1" style:family="paragraph" style:parent-style-name="Title"/>
    <style:style style:name="T1" style:family="text"><style:text-properties fo:font-weight="bold"/></style:style>
    <style:style style:name="T2" style:family="text"><style:text-properties fo:font-style="italic"/></style:style>
    """

    body = """
    <text:tracked-changes><text:p>deleted</text:p></text:tracked-changes>
    <text:p text:style-name="P1">Report</text:p>
    <text:h text:outline-level="2">Part</text:h>
    <text:p>A<text:s text:c="2"/><text:span text:style-name="T1">bold </text:span><text:span
     text:style-name="T1">phrase</text:span>, <text:span text:style-name="T2">it</text:span> and <text:a
     xlink:href="https://x.org">a link</text:a><text:note text:id="ftn0" text:note-class="footnote"><text:note-citation>1</text:note-citation>
     <text:note-body><text:p>Below.</text:p></text:note-body></text:note>.</text:p>
    """

    assert Undoc.convert!(odf("text", body, styles: styles)) ==
             "# Report\n\n## Part\n\nA **bold phrase**, *it* and [a link](https://x.org)[^1].\n\n[^1]: Below."
  end

  test "lists nest, and numbering goes on in another list" do
    styles = """
    <text:list-style style:name="L1"><text:list-level-style-number text:level="1" style:num-format="1"/>
    <text:list-level-style-bullet text:level="2"/></text:list-style>
    """

    item = &"<text:list-item><text:p>#{&1}</text:p>#{&2}</text:list-item>"
    inner = "<text:list>#{item.("b", "")}</text:list>"

    body =
      ~s(<text:list text:style-name="L1">#{item.("a", inner)}<text:list-item>#{inner}</text:list-item></text:list>) <>
        "<text:p>Between</text:p>" <>
        ~s(<text:list text:style-name="L1" text:continue-numbering="true">#{item.("c", "")}</text:list>)

    assert Undoc.convert!(odf("text", body, styles: styles)) ==
             "1. a\n   * b\n   * b\n\nBetween\n\n2. c"
  end

  test "tables, images and the data of charts" do
    body = """
    <table:table><table:table-header-rows><table:table-row><table:table-cell table:number-columns-spanned="2"><text:p>H</text:p></table:table-cell>
    <table:covered-table-cell/></table:table-row></table:table-header-rows>
    <table:table-row><table:table-cell><text:p>1</text:p></table:table-cell><table:table-cell><text:p>2</text:p></table:table-cell></table:table-row></table:table>
    <text:p><draw:frame><draw:image xlink:href="Pictures/a.png"/><svg:desc>A cat</svg:desc></draw:frame></text:p>
    <text:p><draw:frame><draw:object xlink:href="./Object 1"/><draw:image xlink:href="./ObjectReplacements/Object 1"/></draw:frame></text:p>
    """

    chart = """
    <office:document-content xmlns:office="o" xmlns:chart="c" xmlns:table="t" xmlns:text="x"><office:body><office:chart><chart:chart>
    <chart:title><text:p>Sales</text:p></chart:title><table:table><table:table-rows><table:table-row>
    <table:table-cell><text:p>2020</text:p></table:table-cell></table:table-row></table:table-rows></table:table>
    </chart:chart></office:chart></office:body></office:document-content>
    """

    png = <<0x89, "PNG\r\n", 0x1A, "\n", "pixels">>
    file = odf("text", body, files: [{"Object 1/content.xml", chart}, {"Pictures/a.png", png}])

    assert Undoc.convert!(file, images: fn %{media_type: "image/png"} -> "seen" end) ==
             "| H |  |\n| --- | --- |\n| 1 | 2 |\n\n![A cat](a.png)\n\nseen\n\n### Chart: Sales\n\n| 2020 |\n| --- |"
  end

  test "sheets" do
    body = """
    <table:table table:name="One"><table:table-row><table:table-cell office:value-type="string"><text:p>a</text:p></table:table-cell>
    <table:table-cell table:number-columns-repeated="3"/><table:table-cell office:value-type="date" office:date-value="2024-05-06T07:08:09"><text:p>6/5</text:p></table:table-cell></table:table-row>
    <table:table-row table:number-rows-repeated="1048000"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>
    <table:table-row table:number-rows-repeated="2"><table:table-cell office:value-type="float" office:value="1234.5"><text:p>1.234,50</text:p></table:table-cell></table:table-row></table:table>
    """

    assert Undoc.convert!(odf("spreadsheet", body)) ==
             "## One\n\n| a | 2024-05-06 07:08:09 |\n| --- | --- |\n| 1234.5 |  |\n| 1234.5 |  |"
  end

  test "a cell that repeats over the whole sheet stops at the limit" do
    body = """
    <table:table><table:table-row table:number-rows-repeated="1048576">
    <table:table-cell table:number-columns-repeated="16384"><text:p>x</text:p></table:table-cell></table:table-row></table:table>
    """

    assert {:error, %{reason: :too_large}} = Undoc.convert(odf("spreadsheet", body))
  end

  @tag timeout: 10_000
  test "tables that repeat in tables, and a chart that holds itself" do
    nested =
      Enum.reduce(1..5, "<text:p>x</text:p>", fn _, inner ->
        ~s(<table:table><table:table-row table:number-rows-repeated="100">) <>
          ~s(<table:table-cell table:number-columns-repeated="100">#{inner}</table:table-cell></table:table-row></table:table>)
      end)

    assert byte_size(Undoc.convert!(odf("text", nested))) < 1_000_000

    frame = ~s(<text:p><draw:frame><draw:object xlink:href="./O"/></draw:frame></text:p>)

    chart =
      "<d><body><chart><chart><table><table-row><table-cell><p>1</p>#{String.replace(frame, ~r/(text|draw):/, "")}" <>
        "</table-cell></table-row></table></chart></chart></body></d>"

    assert Undoc.convert!(odf("text", frame, files: [{"O/content.xml", chart}])) ==
             "### Chart\n\n| 1 |\n| --- |"
  end

  test "slides, with the title first and the notes last" do
    frame =
      &~s(<draw:frame svg:y="#{&2}cm" #{&3}><draw:text-box><text:p>#{&1}</text:p></draw:text-box></draw:frame>)

    title = ~s(presentation:class="title")
    notes = ~s(presentation:class="notes")

    body =
      "<draw:page>#{frame.("low", 9, "")}#{frame.("high", 2.5, "")}#{frame.("Title", 3, title)}" <>
        "<presentation:notes>#{frame.("Say hi", 1, notes)}</presentation:notes></draw:page><draw:page/>"

    assert Undoc.convert_pages(odf("presentation", body)) ==
             {:ok,
              [
                "<!-- Slide number: 1 -->\n# Title\n\nhigh\n\nlow\n\n### Notes:\nSay hi",
                "<!-- Slide number: 2 -->"
              ]}
  end

  test "files with a password" do
    manifest =
      {"META-INF/manifest.xml",
       "<manifest><file-entry><encryption-data/></file-entry></manifest>"}

    assert {:error, %{reason: :encrypted}} = Undoc.convert(odf("text", "", files: [manifest]))
  end
end
