defmodule Undoc.Pdf.Cid do
  @moduledoc false
  # Chinese, Japanese and Korean fonts that don't say which text their codes are.
  # Their codes follow an encoding that readers are expected to know: the numbers
  # that Adobe gave to the characters of each language, UTF-16, or an older charset.

  alias Undoc.Charset

  @source Path.expand("../../../priv/cids.bin", __DIR__)
  @external_resource @source

  {tables, ""} =
    Enum.map_reduce(~w(Japan1 GB1 CNS1 Korea1), File.read!(@source), fn name, data ->
      <<size::16, table::binary-size(size * 2), rest::binary>> = data
      {{name, table}, rest}
    end)

  for {name, table} <- tables do
    @table table
    defp table(unquote(name)), do: @table
  end

  @orderings ~w(Japan1 GB1 CNS1 Korea1)

  # The predefined encodings, by how their names start or by all of it.
  @encodings [
    {~r/-(UCS2|UTF16)-/, :utf16},
    {~r/\A(90msp?|90pv|83pv|Add|Ext)-RKSJ-/, "shiftjis"},
    {~r/\AEUC-/, "eucjp"},
    {~r/\A(GBK|GBKp|GB|GBpc)-EUC-|\AGBK2K-/, "gbk"},
    {~r/\A(B5pc|ETen-B5|ETenms-B5|HKscs-B5)-/, "big5"},
    {~r/\AKSC(ms|pc)?-(EUC|UHC)-/, "euckr"}
  ]

  # How to read the codes of a font, or nil when it isn't one of these. `encoding`
  # is the name of its encoding and `ordering` the set its characters are from.
  def codec("Identity-" <> _, ordering) when ordering in @orderings, do: {:cid, ordering}
  def codec(name, _ordering) when name in ["H", "V"], do: :jis

  def codec(name, _ordering) when is_binary(name) do
    Enum.find_value(@encodings, fn {names, codec} -> name =~ names && codec end)
  end

  def codec(_name, _ordering), do: nil

  # The character with that number, or "".
  def text(ordering, cid) when ordering in @orderings do
    offset = cid * 2

    case table(ordering) do
      <<_::binary-size(^offset), unit::16, _::binary>> when unit != 0 -> <<unit::utf8>>
      _ -> ""
    end
  end

  def text(_ordering, _cid), do: ""

  # The codes in a string, as [{code, bytes in it, text}].
  def split(codec, bytes) do
    case size(codec, bytes) do
      0 ->
        []

      size ->
        <<code::binary-size(^size), rest::binary>> = bytes
        [{:binary.decode_unsigned(code), size, decode(codec, code)} | split(codec, rest)]
    end
  end

  defp size(_codec, bytes) when byte_size(bytes) < 2, do: byte_size(bytes)
  defp size(:utf16, <<high, _, _, _, _::binary>>) when high in 0xD8..0xDB, do: 4
  defp size("eucjp", <<lead, _::binary>>), do: if(lead == 0x8E or lead >= 0xA1, do: 2, else: 1)

  defp size(charset, <<lead, _::binary>>) when is_binary(charset),
    do: if(Charset.lead?(charset, lead), do: 2, else: 1)

  defp size(_codec, _bytes), do: 2

  defp decode({:cid, ordering}, <<cid::16>>), do: text(ordering, cid)
  defp decode(:utf16, code), do: Charset.decode(code, "utf16be")
  defp decode(:jis, code), do: "\e$B" |> Kernel.<>(code) |> Charset.decode("iso2022jp") |> known()

  defp decode(charset, code) when is_binary(charset),
    do: code |> Charset.decode(charset) |> known()

  defp decode(_codec, _code), do: ""

  defp known(text), do: if(String.contains?(text, "\uFFFD"), do: "", else: text)
end
