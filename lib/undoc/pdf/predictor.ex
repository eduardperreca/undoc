defmodule Undoc.Pdf.Predictor do
  @moduledoc false
  # Data can be stored as the difference from the bytes to the left and in the row
  # above, which compresses better. Images are not read here: a PNG has the same rows.

  import Bitwise

  def undo(data, %{} = params, get) do
    param = fn name, default ->
      n = get.(params[name])
      if is_integer(n) and n > 0, do: n, else: default
    end

    bits = param.("Colors", 1) * param.("BitsPerComponent", 8)
    size = div(bits * param.("Columns", 1) + 7, 8)
    # As many zeros as a pixel has bytes. PDF has up to 32 colours of 16 bits.
    left = List.duplicate(0, bits |> div(8) |> max(1) |> min(64))

    # The first row has zeros above.
    above = :binary.copy(<<0>>, size |> max(1) |> min(byte_size(data)))

    case param.("Predictor", 1) do
      n when n in 10..15 -> data |> rows(nil, above, left, []) |> IO.iodata_to_binary()
      2 when bits == 8 -> data |> rows(1, above, left, []) |> IO.iodata_to_binary()
      # ponytail: TIFF rows of more than one byte a pixel are images, not text.
      _ -> data
    end
  end

  def undo(data, _params, _get), do: data

  # `kind` is how all rows are stored, or nil if each has a byte that says it.
  defp rows(<<kind, rest::binary>>, nil, above, left, acc) when rest != "" do
    {row, rest} = cut(rest, byte_size(above))
    row = row(row, above, kind, left, left, [])
    rows(rest, nil, full(row, above), left, [acc, row])
  end

  defp rows(data, kind, above, left, acc) when kind != nil and data != "" do
    {row, rest} = cut(data, byte_size(above))
    rows(rest, kind, above, left, [acc, row(row, above, kind, left, left, [])])
  end

  defp rows(_end, _kind, _above, _left, acc), do: acc

  # Only the last row can be short, and nothing is below it.
  defp full(row, above), do: if(byte_size(row) == byte_size(above), do: row, else: above)

  defp cut(data, size) do
    size = min(size, byte_size(data))
    {binary_part(data, 0, size), binary_part(data, size, byte_size(data) - size)}
  end

  # `lefts` and `corners` are the last pixel of this row and of the one above.
  defp row(<<byte, row::binary>>, <<up, above::binary>>, kind, [a | lefts], [c | corners], acc) do
    byte = byte + guess(kind, a, up, c) &&& 255
    row(row, above, kind, lefts ++ [byte], corners ++ [up], [byte | acc])
  end

  defp row(_end, _above, _kind, _lefts, _corners, acc),
    do: acc |> Enum.reverse() |> :erlang.list_to_binary()

  defp guess(1, left, _up, _corner), do: left
  defp guess(2, _left, up, _corner), do: up
  defp guess(3, left, up, _corner), do: div(left + up, 2)

  # The one of the three that is the nearest to their slope.
  defp guess(4, left, up, corner) do
    slope = left + up - corner
    Enum.min_by([left, up, corner], &abs(slope - &1))
  end

  defp guess(_none, _left, _up, _corner), do: 0
end
