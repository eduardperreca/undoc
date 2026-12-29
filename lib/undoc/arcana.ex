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
  """

  # Implements Arcana.FileParser. The behaviour isn't declared, since Arcana
  # isn't a dependency.

  @separator "\n\n"

  @doc false
  def supports_binary?, do: true

  @doc false
  def parse(path_or_binary, opts) do
    opts = Keyword.take(opts, [:format, :max_size, :images, :charset, :password])

    if File.regular?(path_or_binary),
      do: parse_file(path_or_binary, opts),
      else: parse_binary(path_or_binary, opts)
  end

  # Other formats need the file name: a CSV looks like plain text.
  defp parse_file(path, opts) do
    if String.downcase(Path.extname(path)) in [".pdf", ".pptx", ".odp"] do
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
