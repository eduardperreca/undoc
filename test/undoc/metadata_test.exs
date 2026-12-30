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
