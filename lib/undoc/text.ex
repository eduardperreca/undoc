defmodule Undoc.Text do
  @moduledoc false

  def convert(binary, _opts) do
    text = decode(binary)
    if String.contains?(text, <<0>>), do: raise(Undoc.Error, reason: :unsupported_format)
    text
  end

  # Text of unknown encoding to UTF-8: a byte order mark decides, then valid
  # UTF-8, then Latin-1.
  def decode(binary) do
    {encoding, size} = :unicode.bom_to_encoding(binary)
    body = binary_part(binary, size, byte_size(binary) - size)

    cond do
      size > 0 and encoding != :utf8 -> to_utf8(body, encoding)
      String.valid?(body) -> body
      true -> :unicode.characters_to_binary(body, :latin1)
    end
  end

  defp to_utf8(body, encoding) do
    case :unicode.characters_to_binary(body, encoding) do
      text when is_binary(text) -> text
      {_, text, _} -> text
    end
  end
end
