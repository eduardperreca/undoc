defmodule Undoc.Zip do
  @moduledoc false
  # OTP's :zip lists the archive. Entries are inflated here because :zip.unzip
  # trusts the sizes in the header, and a zip bomb lies about them.

  alias Undoc.Budget

  def open(binary, budget) do
    case :zip.list_dir(binary) do
      {:ok, entries} ->
        files =
          for {:zip_file, name, info, _comment, offset, packed} <- entries,
              do: {to_string(name), {elem(info, 1), offset, packed}}

        check_size(files, Budget.left(budget))
        order = Enum.map(files, &elem(&1, 0))
        %{binary: binary, budget: budget, order: order, files: Map.new(files)}

      {:error, reason} ->
        raise Undoc.Error, reason: {:malformed, reason}
    end
  end

  defp check_size(files, left) do
    total = Enum.sum(for {_name, {size, _, _}} <- files, do: size)
    if total > left, do: raise(Undoc.Error, reason: :too_large)
  end

  def names(zip), do: zip.order

  def read!(zip, name) do
    read(zip, name) || raise Undoc.Error, reason: {:malformed, {:missing_part, name}}
  end

  def read(zip, name) do
    case zip.files do
      %{^name => entry} ->
        data = read_entry(zip.binary, entry)
        Budget.spend(zip.budget, :read, byte_size(data))
        data

      _ ->
        nil
    end
  end

  defp read_entry(binary, {size, offset, packed}) do
    <<_::binary-size(^offset), "PK", 3, 4, _version::16, flags::little-16, method::little-16,
      _::binary-size(16), name_len::little-16, extra_len::little-16,
      _::binary-size(name_len + extra_len), data::binary-size(^packed), _::binary>> = binary

    if Bitwise.band(flags, 1) == 1, do: raise(Undoc.Error, reason: :encrypted)

    case method do
      0 -> data
      8 -> inflate(data, size, -15)
      _ -> raise Undoc.Error, reason: :unsupported_format
    end
  end

  # Inflates at most `max` bytes. Data cut short gives back what was readable.
  def inflate(data, max, window_bits \\ 15) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, window_bits)
      inflate_loop(z, data, max, [])
    after
      :zlib.close(z)
    end
  end

  defp inflate_loop(z, data, left, acc) do
    {status, out} =
      try do
        :zlib.safeInflate(z, data)
      rescue
        ErlangError -> {:finished, []}
      end

    left = left - IO.iodata_length(out)
    if left < 0, do: raise(Undoc.Error, reason: :too_large)

    case status do
      :continue -> inflate_loop(z, [], left, [acc, out])
      :finished -> IO.iodata_to_binary([acc, out])
    end
  end
end
