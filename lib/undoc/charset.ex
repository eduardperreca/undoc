defmodule Undoc.Charset do
  @moduledoc false
  # Text encodings other than Unicode, to UTF-8. The tables are embedded when
  # this is compiled, so that they are there in an escript too.

  @source Path.expand("../../priv/charsets.bin", __DIR__)
  @external_resource @source

  # In the order of priv/charsets.py, which writes the file.
  @single ~w(windows1250 windows1251 windows1252 windows1253 windows1254 windows1255
             windows1256 windows1257 windows1258 windows874 iso88592 iso88593 iso88594
             iso88595 iso88596 iso88597 iso88598 iso885910 iso885913 iso885914 iso885915
             iso885916 koi8r koi8u macintosh ibm437 ibm850 ibm852 ibm866)
  @double ~w(shiftjis gbk big5 euckr)
  @double_size 126 * 191 * 2

  @aliases %{
    "ascii" => "windows1252",
    "usascii" => "windows1252",
    "latin1" => "windows1252",
    # What browsers do too: the wider one of the pair, since many files that say
    # they are the narrow one aren't.
    "iso88591" => "windows1252",
    "iso88599" => "windows1254",
    "iso885911" => "windows874",
    "tis620" => "windows874",
    "iso88598i" => "iso88598",
    "latin2" => "iso88592",
    "latin9" => "iso885915",
    "koi8" => "koi8r",
    "macroman" => "macintosh",
    "sjis" => "shiftjis",
    "xsjis" => "shiftjis",
    "mskanji" => "shiftjis",
    "windows31j" => "shiftjis",
    "gb2312" => "gbk",
    "gb18030" => "gbk",
    "euccn" => "gbk",
    "xgbk" => "gbk",
    "big5hkscs" => "big5",
    "ksc56011987" => "euckr",
    "uhc" => "euckr",
    "unicode11utf8" => "utf8"
  }

  # Windows code pages that aren't called "windows-" and their number.
  @codepages %{
    437 => "ibm437",
    850 => "ibm850",
    852 => "ibm852",
    866 => "ibm866",
    932 => "shiftjis",
    936 => "gbk",
    949 => "euckr",
    950 => "big5",
    1200 => "utf16le",
    1201 => "utf16be",
    10_000 => "macintosh",
    20_127 => "windows1252",
    20_866 => "koi8r",
    20_932 => "eucjp",
    21_866 => "koi8u",
    28_591 => "windows1252",
    28_592 => "iso88592",
    28_595 => "iso88595",
    28_597 => "iso88597",
    28_599 => "windows1254",
    28_605 => "iso885915",
    32_768 => "macintosh",
    50_220 => "iso2022jp",
    50_221 => "iso2022jp",
    50_222 => "iso2022jp",
    51_932 => "eucjp",
    51_936 => "gbk",
    51_949 => "euckr",
    54_936 => "gbk",
    65_001 => "utf8"
  }

  # "cp437" is not a "windows437".
  @dos for {number, name} <- @codepages, number < 1000, into: %{}, do: {"windows#{number}", name}

  @other ~w(utf8 utf16 utf16le utf16be eucjp iso2022jp)

  # The name used here for a charset, or nil for one that isn't known.
  def name(codepage) when is_integer(codepage),
    do: @codepages[codepage] || name("windows#{codepage}")

  def name(label) when is_binary(label) do
    name = label |> String.downcase() |> String.replace(~r/[^a-z0-9]/, "")
    name = Regex.replace(~r/\Acp(?=\d)|\Axcp(?=\d)/, name, "windows")
    name = @aliases[name] || @dos[name] || name
    if name in @single or name in @double or name in @other, do: name
  end

  def name(nil), do: nil

  # `name` is one that name/1 gave. Codes that aren't used become U+FFFD.
  def decode(bytes, "utf8"), do: String.replace_invalid(bytes)
  def decode(bytes, name) when name in ["utf16", "utf16le"], do: utf16(bytes, :little)
  def decode(bytes, "utf16be"), do: utf16(bytes, :big)
  def decode(bytes, "eucjp"), do: eucjp(bytes, "")
  def decode(bytes, "iso2022jp"), do: iso2022jp(bytes, :ascii, "")

  def decode(bytes, name) when name in @single,
    do: for(<<byte <- bytes>>, into: "", do: single(name, byte))

  def decode(bytes, name) when name in @double, do: double(bytes, name, "")

  @data File.read!(@source)

  for {name, i} <- Enum.with_index(@single) do
    @table binary_part(@data, i * 256, 256)
    defp table(unquote(name)), do: @table
  end

  for {name, i} <- Enum.with_index(@double) do
    @table binary_part(@data, length(@single) * 256 + i * @double_size, @double_size)
    defp table(unquote(name)), do: @table
  end

  defp utf16(bytes, order), do: unicode(bytes, {:utf16, order})

  # Half a character, as text cut in the middle has, takes only itself away.
  def unicode(bytes, encoding), do: bytes |> unicode(encoding, []) |> IO.iodata_to_binary()

  defp unicode(bytes, encoding, acc) do
    unit = if match?({:utf32, _}, encoding), do: 4, else: 2

    case :unicode.characters_to_binary(bytes, encoding) do
      {:error, text, <<_::binary-size(^unit), rest::binary>>} ->
        unicode(rest, encoding, [acc, text, "\uFFFD"])

      {_, text, _} ->
        [acc, text]

      text ->
        [acc, text]
    end
  end

  defp single(_name, byte) when byte < 128, do: <<byte>>
  defp single(name, byte), do: name |> table() |> char((byte - 128) * 2)

  defp char(table, offset) do
    case table do
      <<_::binary-size(^offset), 0::16, _::binary>> -> "\uFFFD"
      <<_::binary-size(^offset), unit::16, _::binary>> -> <<unit::utf8>>
    end
  end

  # One character of a double-byte charset.
  defp pair(name, lead, trail) when lead in 0x81..0xFE and trail in 0x40..0xFE,
    do: name |> table() |> char(((lead - 0x81) * 191 + trail - 0x40) * 2)

  defp pair(_name, _lead, _trail), do: "\uFFFD"

  # Half-width katakana take one byte in Shift JIS.
  def lead?("shiftjis", byte), do: byte in 0x81..0x9F or byte in 0xE0..0xFC
  def lead?(_name, byte), do: byte in 0x81..0xFE

  defp one("shiftjis", byte) when byte in 0xA1..0xDF, do: <<byte - 0xA1 + 0xFF61::utf8>>
  defp one("gbk", 0x80), do: "€"
  defp one(_name, byte) when byte < 128, do: <<byte>>
  defp one(_name, _byte), do: "\uFFFD"

  defp double(<<byte, rest::binary>>, name, acc) when byte < 128,
    do: double(rest, name, <<acc::binary, byte>>)

  # The characters that only GB 18030 has take four bytes, and are not in the table.
  defp double(<<a, b, c, d, rest::binary>>, "gbk", acc)
       when a in 0x81..0xFE and b in 0x30..0x39 and c in 0x81..0xFE and d in 0x30..0x39,
       do: double(rest, "gbk", acc <> "\uFFFD")

  defp double(<<lead, rest::binary>>, name, acc) do
    case {lead?(name, lead), rest} do
      {true, <<trail, rest::binary>>} when trail >= 0x40 ->
        double(rest, name, acc <> pair(name, lead, trail))

      _ ->
        double(rest, name, acc <> one(name, lead))
    end
  end

  defp double("", _name, acc), do: acc

  # EUC-JP and ISO-2022-JP give the row and cell of the same table as Shift JIS.
  defp jis(row, cell) when row in 1..94 and cell in 1..94 do
    lead = div(row - 1, 2) + if(row <= 62, do: 0x81, else: 0xC1)

    trail =
      cond do
        rem(row, 2) == 0 -> cell + 0x9E
        cell >= 64 -> cell + 0x40
        true -> cell + 0x3F
      end

    pair("shiftjis", lead, trail)
  end

  defp jis(_row, _cell), do: "\uFFFD"

  defp eucjp(<<0x8E, kana, rest::binary>>, acc),
    do: eucjp(rest, acc <> one("shiftjis", kana))

  defp eucjp(<<0x8F, _, _, rest::binary>>, acc), do: eucjp(rest, acc <> "\uFFFD")

  defp eucjp(<<a, b, rest::binary>>, acc) when a >= 0xA1 and b >= 0xA1,
    do: eucjp(rest, acc <> jis(a - 0xA0, b - 0xA0))

  defp eucjp(<<byte, rest::binary>>, acc) when byte < 128, do: eucjp(rest, <<acc::binary, byte>>)
  defp eucjp(<<_, rest::binary>>, acc), do: eucjp(rest, acc <> "\uFFFD")
  defp eucjp("", acc), do: acc

  # Seven bits, with escape sequences that switch between the sets.
  defp iso2022jp(<<"\e$", set, rest::binary>>, _, acc) when set in ~c"@B",
    do: iso2022jp(rest, :double, acc)

  defp iso2022jp("\e(I" <> rest, _, acc), do: iso2022jp(rest, :kana, acc)
  defp iso2022jp(<<"\e(", _, rest::binary>>, _, acc), do: iso2022jp(rest, :ascii, acc)

  # A line always starts in ASCII.
  defp iso2022jp("\n" <> rest, _, acc), do: iso2022jp(rest, :ascii, acc <> "\n")

  defp iso2022jp(<<a, b, rest::binary>>, :double, acc) when a in 0x21..0x7E,
    do: iso2022jp(rest, :double, acc <> jis(a - 0x20, b - 0x20))

  defp iso2022jp(<<byte, rest::binary>>, :kana, acc),
    do: iso2022jp(rest, :kana, acc <> one("shiftjis", byte + 0x80))

  defp iso2022jp(<<byte, rest::binary>>, set, acc),
    do: iso2022jp(rest, set, acc <> one("ascii", byte))

  defp iso2022jp("", _set, acc), do: acc
end
