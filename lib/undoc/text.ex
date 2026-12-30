defmodule Undoc.Text do
  @moduledoc false

  alias Undoc.Charset

  def convert(binary, opts) do
    text = decode(binary, opts)
    if String.contains?(text, <<0>>), do: raise(Undoc.Error, reason: :unsupported_format)
    text
  end

  # Text of unknown encoding to UTF-8: a byte order mark decides, then what can
  # only be one encoding, then what the document says of itself, then the
  # `:charset` option, then Windows-1252, the most common of the others.
  def decode(binary, opts \\ []) do
    {encoding, size} = :unicode.bom_to_encoding(binary)
    body = binary_part(binary, size, byte_size(binary) - size)

    cond do
      size > 0 and encoding != :utf8 -> to_utf8(body, encoding)
      japanese?(body) -> Charset.decode(body, "iso2022jp")
      String.valid?(body, :fast_ascii) -> body
      true -> Charset.decode(body, declared(body) || opts[:charset] || "windows1252")
    end
  end

  # ISO-2022-JP is all ASCII, and its escape sequences are in no other text.
  defp japanese?(body),
    do: :binary.match(body, ["\e$B", "\e$@"]) != :nomatch and String.valid?(body)

  # What an XML declaration or the head of an HTML page says. Text that says it is
  # in Unicode and isn't is not believed.
  defp declared(binary) do
    start = binary_part(binary, 0, min(byte_size(binary), 2048))

    with [_, label] <-
           Regex.run(~r/\A\s*<\?xml[^>]*?encoding\s*=\s*["']([\w.:-]+)/, start) ||
             Regex.run(~r/<meta[^>]*?charset\s*=\s*["']?\s*([\w.:-]+)/i, start),
         name when name not in [nil, "utf8", "utf16", "utf16le", "utf16be"] <-
           Charset.name(label) do
      name
    else
      _ -> nil
    end
  end

  defp to_utf8(body, encoding) do
    case :unicode.characters_to_binary(body, encoding) do
      text when is_binary(text) -> text
      {_, text, _} -> text
    end
  end
end
