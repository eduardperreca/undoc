defmodule Undoc.MetadataTest do
  use ExUnit.Case, async: true

  @empty %{title: nil, author: nil, created_at: nil, modified_at: nil}

  defp fixture(name) do
    {:ok, metadata} = Undoc.metadata(File.read!(Path.join("test/fixtures", name)))
    metadata
  end

  defp pdf_info(info),
    do: "%PDF-1.4\n1 0 obj\n<< #{info} >>\nendobj\ntrailer\n<< /Info 1 0 R >>"

  test "Office, old Excel, EPUB and Outlook" do
    assert %{author: "Adam Fourney", created_at: ~U[2024-03-15 05:45:00Z]} = fixture("test.docx")
    assert %{title: "AutoGen: Enabling Next-Gen" <> _} = fixture("test.pptx")

    assert %{author: "Adam Fourney", created_at: ~U[2015-06-05 18:17:20Z]} = fixture("test.xlsx")
    assert %{author: "Adam Fourney", created_at: ~U[2015-06-05 18:17:20Z]} = fixture("test.xls")
    assert %{title: "Test EPUB Document", author: "Test Author"} = fixture("test.epub")

    assert %{title: "Test Email Message", created_at: ~U[2024-12-22 08:23:00Z]} =
             fixture("test_outlook_msg.msg")

    assert fixture("test_notebook.ipynb") == @empty
  end

  test "PDF, also encrypted, with times in UTC" do
    assert fixture("encrypted_metadata.pdf") == %{
             title: "Café menu",
             author: "Ada",
             created_at: ~U[2024-01-31 08:30:00Z],
             modified_at: nil
           }

    info = "/Title <FEFF00E90021> /Author (A\\222s) /CreationDate (D:2024) /ModDate (soon)"

    assert Undoc.metadata(pdf_info(info)) ==
             {:ok,
              %{
                title: "é!",
                author: "A™s",
                created_at: ~U[2024-01-01 00:00:00Z],
                modified_at: nil
              }}
  end

  defp pdf_xmp(xmp, info \\ "") do
    "%PDF-2.0\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R /Metadata 3 0 R >>\nendobj\n" <>
      "3 0 obj\n<< /Type /Metadata /Subtype /XML /Length #{byte_size(xmp)} >>\n" <>
      "stream\n#{xmp}\nendstream\nendobj\n" <>
      "4 0 obj\n<< #{info} >>\nendobj\ntrailer\n<< /Root 1 0 R /Info 4 0 R >>"
  end

  @xmp """
  <?xpacket begin="\uFEFF" id="W5M0MpCehiHzreSzNTczkc9d"?>
  <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF>
  <rdf:Description rdf:about="" xmp:ModifyDate="2024-02">
    <dc:title><rdf:Alt>
      <rdf:li xml:lang="it">Relazione</rdf:li><rdf:li xml:lang="x-default">Q&amp;A
      report</rdf:li>
    </rdf:Alt></dc:title>
    <pdfx:title>Other</pdfx:title>
  </rdf:Description>
  <rdf:Description rdf:about="">
    <dc:creator><rdf:Seq><rdf:li>Ada</rdf:li><rdf:li>Zoë</rdf:li></rdf:Seq></dc:creator>
    <xmp:CreateDate>2024-01-31T09:30:15.25-05:00</xmp:CreateDate>
  </rdf:Description>
  </rdf:RDF></x:xmpmeta>
  <?xpacket end="w"?>
  """

  test "PDF with XMP" do
    only_xmp = %{
      title: "Q&A report",
      author: "Ada, Zoë",
      created_at: ~U[2024-01-31 14:30:15Z],
      modified_at: ~U[2024-02-01 00:00:00Z]
    }

    assert Undoc.metadata(pdf_xmp(@xmp)) == {:ok, only_xmp}

    # /Info wins, where it says something.
    info = "/Title (Report) /Author ( ) /CreationDate (soon)"
    assert Undoc.metadata(pdf_xmp(@xmp, info)) == {:ok, %{only_xmp | title: "Report"}}

    for broken <- [
          "",
          "<rdf:RDF><a>",
          "<rdf:RDF></rdf:RDF<",
          "<!DOCTYPE a [<!ENTITY b 'c'>]><rdf:RDF/>",
          "<rdf:RDF/>"
        ] do
      assert Undoc.metadata(pdf_xmp(broken, "/Title (Report)")) ==
               {:ok, %{@empty | title: "Report"}}
    end
  end

  test "XMP left plain in an encrypted PDF" do
    update =
      "\n3 0 obj\n<< /Type /Catalog /Pages 1 0 R /Metadata 99 0 R >>\nendobj\n" <>
        "99 0 obj\n<< /Type /Metadata /Length #{byte_size(@xmp)} >>\n" <>
        "stream\n#{@xmp}\nendstream\nendobj\n"

    assert {:ok, %{title: "Café menu", modified_at: ~U[2024-02-01 00:00:00Z]}} =
             Undoc.metadata(File.read!("test/fixtures/encrypted_metadata.pdf") <> update)
  end

  test "HTML and mail" do
    html = """
    <html><head><title> A
    page </title><meta name="Author" content="Ada">
    <meta property="article:published_time" content="2024-01-31T09:30:00+01:00"></head>
    <body><svg><title>Icon</title></svg></body></html>
    """

    assert Undoc.metadata(html) ==
             {:ok,
              %{
                title: "A page",
                author: "Ada",
                created_at: ~U[2024-01-31 08:30:00Z],
                modified_at: nil
              }}

    mail = "From: a@x.org\r\nSubject: Hi\r\nDate: Wed, 31 Jan 2024 09:30:00 -0500\r\n\r\nBody"

    assert Undoc.metadata(mail, format: :eml) ==
             {:ok,
              %{
                title: "Hi",
                author: "a@x.org",
                created_at: ~U[2024-01-31 14:30:00Z],
                modified_at: nil
              }}
  end

  test "errors are those of convert/2" do
    encrypted = File.read!("test/fixtures/encrypted_password.pdf")
    assert {:error, %Undoc.Error{reason: :encrypted}} = Undoc.metadata(encrypted)
    assert {:error, %Undoc.Error{}} = Undoc.metadata("PK\x03\x04 broken", format: :docx)
  end
end
