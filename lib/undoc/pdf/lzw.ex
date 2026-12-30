defmodule Undoc.Pdf.Lzw do
  @moduledoc false
  # The compression of PDFs from before Flate. Codes below 256 are bytes, 256 empties
  # the table and 257 is the end. Each code adds to the table the bytes of the one
  # before it and the first of its own, and codes grow from 9 to 12 bits with it.

  @table_full 4096

  # At most `max` bytes. Data cut short gives back what was readable.
  def decode(data, max), do: decode(data, %{}, nil, max, [])

  defp decode(_data, _table, _last, left, _acc) when left < 0,
    do: raise(Undoc.Error, reason: :too_large)

  defp decode(data, table, last, left, acc) do
    next = 258 + map_size(table)
    bits = bits(next)

    case data do
      <<256::size(^bits), rest::bitstring>> ->
        decode(rest, %{}, nil, left, acc)

      <<code::size(^bits), rest::bitstring>> when code != 257 ->
        if bytes = bytes(code, next, table, last) do
          table = add(table, next, last, bytes)
          decode(rest, table, bytes, left - byte_size(bytes), [acc, bytes])
        else
          IO.iodata_to_binary(acc)
        end

      _end ->
        IO.iodata_to_binary(acc)
    end
  end

  # A code too soon, as nearly all writers do.
  defp bits(next) when next < 511, do: 9
  defp bits(next) when next < 1023, do: 10
  defp bits(next) when next < 2047, do: 11
  defp bits(_next), do: 12

  defp bytes(code, _next, _table, _last) when code < 256, do: <<code>>
  # The code that is being made: it ends as it starts.
  defp bytes(next, next, _table, <<first, _::binary>> = last), do: <<last::binary, first>>
  defp bytes(code, _next, table, _last), do: table[code]

  defp add(table, next, last, _bytes) when last == nil or next == @table_full, do: table

  defp add(table, next, last, <<first, _::binary>>),
    do: Map.put(table, next, <<last::binary, first>>)
end
