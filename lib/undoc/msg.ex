defmodule Undoc.Msg do
  @moduledoc false
  # Outlook messages. Each property is a stream named after its number and type.

  alias Undoc.{Budget, Charset, Eml, Html, Ole, Text}

  @properties "__properties_version1.0"

  # The message as Markdown, and its attachments as {name, data}.
  def read(binary, opts) do
    ole = Ole.open(binary)
    # The numbers of the message itself come after a header of 32 bytes.
    <<_::binary-32, entries::binary>> = Ole.read(ole, @properties)

    numbers =
      for <<_::16, id::little-16, _::32, value::binary-8 <- entries>>, into: %{}, do: {id, value}

    codepage = fn id -> with <<n::little-32, _::32>> <- numbers[id], do: Charset.name(n) end
    charset = codepage.(0x3FFD) || opts[:charset]
    string = &string(ole, &1, charset)

    name = string.("0C1A")
    address = Enum.find([string.("5D01"), string.("0C1F")], "", &(&1 =~ "@"))

    from =
      cond do
        address in ["", name] -> name
        name == "" -> address
        true -> "#{name} <#{address}>"
      end

    fields = [
      {"From", from},
      {"To", string.("0E04")},
      {"Cc", string.("0E03")},
      {"Date", date(numbers[0x0039] || numbers[0x0E06])}
    ]

    plain = string.("1000")
    body = if String.trim(plain) == "", do: html(ole, codepage.(0x3FDE) || charset), else: plain
    files = attachments(ole, charset, opts[:budget])
    {Eml.render(string.("0037"), fields, String.replace(body, "\r\n", "\n"), files), files}
  end

  # Type 001F is UTF-16 and 001E the code page of the message.
  defp string(ole, prefix \\ "", id, charset) do
    wide = Ole.read(ole, "#{prefix}__substg1.0_#{id}001F")
    narrow = wide == nil && Ole.read(ole, "#{prefix}__substg1.0_#{id}001E")

    text =
      cond do
        wide -> Charset.decode(wide, "utf16le")
        narrow -> Text.decode(narrow, charset: charset)
        true -> ""
      end

    String.trim_trailing(text, <<0>>)
  end

  defp html(ole, charset) do
    case Ole.read(ole, "__substg1.0_10130102") do
      nil -> ole |> string("1013", charset) |> Html.convert([])
      bytes -> Html.convert(bytes, charset: charset)
    end
  end

  # Attached messages are storages and not files, so they are only named.
  defp attachments(ole, charset, budget) do
    for name <- Enum.sort(Ole.names(ole)),
        [_, prefix] <- [Regex.run(~r/\A(__attach_version1\.0_#[0-9A-F]+\/)__properties/i, name)] do
      names = for id <- ["3707", "3704", "3001"], do: string(ole, prefix, id, charset)
      file = Enum.find(names, "attachment", &(&1 != ""))
      data = Ole.read(ole, prefix <> "__substg1.0_37010102") || ""
      # Many can name the same sectors of the file.
      Budget.spend(budget, :read, byte_size(data))
      {file, data}
    end
  end

  # Tenths of microseconds since 1601.
  defp date(<<ticks::little-64>>) when ticks > 0 do
    ~N[1601-01-01 00:00:00]
    |> NaiveDateTime.add(div(ticks, 10_000_000))
    |> Calendar.strftime("%Y-%m-%d %H:%M:%S UTC")
  end

  defp date(_), do: ""
end
