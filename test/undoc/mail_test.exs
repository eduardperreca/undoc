defmodule Undoc.MailTest do
  use ExUnit.Case, async: true

  @head "Message-ID: <1@x>\r\nFrom: =?utf-8?Q?Zo=C3?= =?utf-8?Q?=AB?= <zoe@x.org>\r\nTo: b@x.org\r\nSubject: Long\r\n subject\r\n"

  defp mixed(parts) do
    body = for part <- parts, into: "", do: "--B\r\n#{part}\r\n"
    @head <> "Content-Type: multipart/mixed; boundary=\"B\"\r\n\r\n#{body}--B--\r\nbye"
  end

  defp file(name, data, encoding \\ "base64") do
    "Content-Type: application/octet-stream\r\nContent-Disposition: attachment; #{name}\r\n" <>
      "Content-Transfer-Encoding: #{encoding}\r\n\r\n#{data}"
  end

  test "headers, charsets and encodings" do
    mail =
      @head <>
        "Content-Type: text/plain; charset=koi8-r\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n=F0=D2=\r\n=C9=D7=C5=D4\r\n"

    assert Undoc.convert!(mail) ==
             "# Long subject\n\n**From:** Zoë <zoe@x.org>\n**To:** b@x.org\n\nПривет"
  end

  test "the plain version is read, or the HTML one when there is none" do
    alternative = fn plain ->
      @head <>
        "Content-Type: multipart/alternative; boundary=b\r\n\r\n--b\r\n\r\n#{plain}\r\n" <>
        "--b\r\nContent-Type: text/html\r\n\r\n<p>Some <b>HTML</b></p>\r\n--b--"
    end

    assert Undoc.convert!(alternative.("Plain")) =~ ~r/\n\nPlain\z/
    assert Undoc.convert!(alternative.("")) =~ ~r/\n\nSome \*\*HTML\*\*\z/
  end

  test "attachments are converted, but not those of attached mail or archives" do
    inner = mixed(["\r\nInner", file("filename=deep.csv", Base.encode64("no,no"))])
    inner = String.replace(inner, ["--B", "\"B\""], &String.replace(&1, "B", "C"))

    mail =
      mixed([
        "\r\nHello",
        file("filename*0*=utf-8''d%C3%A0ta; filename*1=.csv", Base.encode64("a,b")),
        file("filename=x.bin", Base.encode64(<<0, 1, 2>>)),
        "Content-Type: message/rfc822\r\n\r\n" <> inner
      ])

    markdown = Undoc.convert!(mail)
    assert markdown =~ "**Attachments:** dàta.csv, x.bin, Long subject.eml\n\nHello\n\n"
    assert markdown =~ "## File: dàta.csv\n\n| a | b |"
    assert markdown =~ "## File: Long subject.eml\n\n# Long subject"
    assert markdown =~ "**Attachments:** deep.csv\n\nInner"
    refute markdown =~ "| no |"
    refute markdown =~ "bye"
  end

  test "text that only looks like mail stays as it is" do
    text = "From: me\nSubject: a note\n\nNothing here."
    assert Undoc.convert!(text) == text
    assert Undoc.convert!(text, format: :eml) =~ "# a note"
  end

  test "Outlook messages" do
    assert Undoc.convert_file!("test/fixtures/test_outlook_msg.msg") ==
             "# Test Email Message\n\n**From:** M. C. Kurtuluş <test.sender@example.com>\n" <>
               "**To:** test.recipient@example.com\n**Date:** 2024-12-22 08:23:00 UTC\n\n" <>
               "This is the body of the test email message"
  end

  test "a table of sectors that loops ends" do
    file = File.read!("test/fixtures/test_outlook_msg.msg")

    for offset <- 512..byte_size(file)//97 do
      <<before::binary-size(^offset), _::32, rest::binary>> = file <> <<0::32>>
      assert {tag, _} = Undoc.convert(before <> <<offset::little-32>> <> rest)
      assert tag in [:ok, :error]
    end
  end
end
