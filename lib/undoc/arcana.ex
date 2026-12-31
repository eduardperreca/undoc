defmodule Undoc.Arcana do
  @moduledoc """
  A file parser for [Arcana](https://hex.pm/packages/arcana), the RAG library.

  It reads PDFs without Poppler, and formats Arcana has no parser for:

      config :arcana,
        pdf_parser: Undoc.Arcana,
        file_parsers: %{
          ".docx" => Undoc.Arcana,
          ".pptx" => Undoc.Arcana,
          ".xlsx" => Undoc.Arcana,
          ".odt" => Undoc.Arcana
        }

  It takes paths and binaries, so `Arcana.ingest_binary/2` works too. PDF pages
  and slides are reported to Arcana, which stores `"page_start"` and
  `"page_end"` with each chunk.

  The options are those of `Undoc`: `{Undoc.Arcana, max_size: 50_000_000}`.

  Arcana calls it in the same way for both, so a file whose content is the path of a
  document on your server is taken for that path. If you ingest binaries from people
  you don't trust, and no paths, pass `binary: true` and the disk is never read.
  """

  # Implements Arcana.FileParser. The behaviour isn't declared, since Arcana
  # isn't a dependency.

  @separator "\n\n"

  # Arcana doesn't say whether it gives a path or a binary, and an upload with the
  # text "/etc/passwd" looks like the first. Only documents are read from the disk.
  @extensions ~w(.pdf .doc .dot .docx .docm .dotx .pptx .pptm .potx .xlsx .xlsm .xltx .xls .rtf .odt .ods .odp
                 .eml .msg .epub .html .htm .xhtml .rss .atom .xml .csv .tsv .ipynb .zip)

  @doc false
  def supports_binary?, do: true

  @doc false
  def parse(path_or_binary, opts) do
    {binary?, opts} = Keyword.pop(opts, :binary, false)
    opts = Keyword.take(opts, [:format, :max_size, :images, :charset, :password])

    cond do
      binary? or not File.regular?(path_or_binary) -> parse_binary(path_or_binary, opts)
      extension(path_or_binary) in @extensions -> parse_file(path_or_binary, opts)
      true -> {:error, %Undoc.Error{reason: :unsupported_format}}
    end
  end

  defp extension(path), do: path |> Path.extname() |> String.downcase()

  # Other formats need the file name: a CSV looks like plain text.
  defp parse_file(path, opts) do
    if extension(path) in ~w(.pdf .pptx .odp) do
      with {:ok, binary} <- File.read(path), do: parse_binary(binary, opts)
    else
      Undoc.convert_file(path, opts)
    end
  end

  defp parse_binary(binary, opts) do
    with {:ok, pages} <- Undoc.convert_pages(binary, opts) do
      {:ok, Enum.join(pages, @separator), %{pages: ranges(pages)}}
    end
  end

  # Byte offsets of each page in the joined text.
  defp ranges(pages) do
    {ranges, _offset} =
      pages
      |> Enum.with_index(1)
      |> Enum.map_reduce(0, fn {page, number}, start ->
        stop = start + byte_size(page)
        {%{number: number, start: start, end: stop}, stop + byte_size(@separator)}
      end)

    ranges
  end
end
