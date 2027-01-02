defmodule Undoc do
  @moduledoc """
  Converts documents to Markdown, for LLM prompts, RAG pipelines and search.

  It reads PDF, Word, PowerPoint, Excel, OpenDocument, RTF, email, EPUB, HTML and more,
  and keeps headings, lists and tables. Everything runs in the BEAM: there is no Python, no NIF and
  no external program.

      {:ok, markdown} = Undoc.convert_file("report.docx")
      {:ok, markdown} = Undoc.convert(upload_binary)

  New here? Start with [Getting started](getting_started.md).

  ## Public API

    * `convert_file/2` - convert a file on disk
    * `convert/2` - convert a document held in memory
    * `convert_pages/2` - the same, one item per page or slide
    * `chunks/2` - split the result for embeddings, with the headings and pages of
      each part
    * `convert_file!/2` and `convert!/2` - return the Markdown or raise
    * `Undoc.Error` - why a conversion failed
    * `Undoc.Arcana` - file parser for the Arcana RAG library
    * `Undoc.Jido` - action that lets a Jido agent read documents

  ## Example

      iex> Undoc.convert!("name,qty\\npen,2", format: :csv)
      "| name | qty |\\n| --- | --- |\\n| pen | 2 |"

  ## Options

    * `:format` - skip detection and use this format.
    * `:max_size` - the most bytes a compressed file may expand to, 256 MiB by
      default. Files over the limit return an error with reason `:too_large`. A part
      counts each time it is used, and files inside a file count together.
    * `:charset` - the encoding of text that isn't Unicode and doesn't say what it
      is, such as `"windows-1251"` or `"shift_jis"`. It is `"windows-1252"`, for
      Western European languages, by default.
    * `:password` - the password of a PDF that asks for one, the one to open it or
      the one of its owner.
    * `:images` - a function that gives the text of an image, from OCR or from a
      model that describes pictures. See `t:image/0` and [Images and scans](images.md).

          Undoc.convert_file("scan.pdf", images: fn image -> MyApp.OCR.read(image.data) end)
  """

  alias Undoc.{Budget, Charset, Chunks, Csv, Doc, Docx, Eml, Epub, Feed, Html, Images, Msg}
  alias Undoc.{Metadata, Notebook, Odf, Ole, Package, Pdf, Pptx, Rtf, Text, Xls}
  alias Undoc.{Xlsx, Zip}

  @typedoc """
  The format of a document. `:feed` is RSS or Atom, `:csv` includes TSV, `:ipynb`
  is a Jupyter notebook, `:msg` is an Outlook message, `:eml` any other email, and
  `:text` is plain text, JSON or XML, kept as it is.
  """
  @type format ::
          :pdf
          | :docx
          | :pptx
          | :doc
          | :xlsx
          | :xls
          | :odt
          | :ods
          | :odp
          | :eml
          | :msg
          | :rtf
          | :epub
          | :html
          | :feed
          | :csv
          | :ipynb
          | :zip
          | :text

  @typedoc "See the options in the module documentation."
  @type option ::
          {:format, format}
          | {:max_size, pos_integer}
          | {:charset, String.t()}
          | {:password, String.t()}
          | {:images, (image -> String.t() | nil)}

  @typedoc """
  What the `:images` function gets: the bytes of an image file, and what they
  are, one of `"image/png"`, `"image/jpeg"`, `"image/gif"`, `"image/webp"`,
  `"image/bmp"` and `"image/tiff"`.
  """
  @type image :: %{data: binary, media_type: String.t()}

  @typedoc """
  A part of a document, from `chunks/2`: its Markdown, the headings all of it is
  under, from the outermost, and the pages it comes from, `nil` when they aren't
  known.
  """
  @type chunk :: %{text: String.t(), headings: [String.t()], pages: Range.t() | nil}

  @typedoc "A table, the headings it is under, and its page if `tables/1` got pages."
  @type table :: %{rows: [[String.t()]], headings: [String.t()], page: pos_integer | nil}

  @typedoc "What `metadata/2` gives."
  @type metadata :: %{
          title: String.t() | nil,
          author: String.t() | nil,
          created_at: DateTime.t() | nil,
          modified_at: DateTime.t() | nil
        }

  @max_size 256 * 1024 * 1024
  @converters %{
    pdf: Pdf,
    docx: Docx,
    pptx: Pptx,
    doc: Doc,
    xlsx: Xlsx,
    xls: Xls,
    rtf: Rtf,
    odt: Odf,
    ods: Odf,
    odp: Odf,
    epub: Epub,
    html: Html,
    feed: Feed,
    csv: Csv,
    ipynb: Notebook,
    text: Text
  }
  # Formats that hold other files.
  @mail %{eml: Eml, msg: Msg}
  @containers [:zip, :eml, :msg]

  @doc """
  Reads the file at `path` and converts it.

  The format is detected from the content, and from the extension for those that
  look like plain text, such as CSV.

      Undoc.convert_file("report.pdf")
      #=> {:ok, "# Report\\n\\n..."}

      Undoc.convert_file("missing.pdf")
      #=> {:error, %Undoc.Error{reason: :enoent}}
  """
  @spec convert_file(Path.t(), [option]) :: {:ok, String.t()} | {:error, Undoc.Error.t()}
  def convert_file(path, opts \\ []) do
    opts = options!(opts)

    case File.read(path) do
      {:ok, binary} -> convert_named(binary, path, opts)
      {:error, reason} -> {:error, %Undoc.Error{reason: reason}}
    end
  end

  @doc """
  Converts a document held in memory.

  The format is detected from the content. CSV can't be told from plain text
  that way, so pass `format: :csv`.
  """
  @spec convert(binary, [option]) :: {:ok, String.t()} | {:error, Undoc.Error.t()}
  def convert(binary, opts \\ []) when is_binary(binary),
    do: convert_named(binary, "", options!(opts))

  @doc """
  Converts a document held in memory page by page, to cite the page a passage
  comes from.

  The list has one item per PDF page or slide, blank ones included.
  Other formats have no pages and give a single item.

      {:ok, pages} = Undoc.convert_pages(binary)
      for {text, number} <- Enum.with_index(pages, 1), do: {number, text}
  """
  @spec convert_pages(binary, [option]) :: {:ok, [String.t()]} | {:error, Undoc.Error.t()}
  def convert_pages(binary, opts \\ []) when is_binary(binary),
    do: convert_pages(binary, "", opts)

  # With the name of the file, which tells CSV and others from plain text.
  @doc false
  def convert_pages(binary, name, opts) do
    attempt(binary, name, options!(opts), fn format, opts ->
      pages = if format in [:pdf, :pptx, :odp], do: @converters[format].pages(binary, opts)
      Enum.map(pages || [run(binary, format, opts)], &String.trim/1)
    end)
  end

  @doc """
  Splits converted text into chunks, to embed them or to fit them in a prompt.

  Pass the pages of `convert_pages/2` to know which ones a chunk comes from, or a
  string.

      {:ok, pages} = Undoc.convert_pages(binary)

      Undoc.chunks(pages)
      #=> [%{text: "## Results\\n\\n...", headings: ["Report", "Results"], pages: 3..4}, ...]

  A chunk ends where a section or a paragraph does. What is longer than a chunk is
  cut between list items, sentences or words, a table between rows, with its header
  in every part, and code between lines. A paragraph that goes on in the next page
  is put back together.

  ## Options

    * `:max` - the size of the largest chunk, 2000 by default.
    * `:size` - a function that measures a text. It counts characters by default:
      pass the one of your tokenizer to count tokens. It is called on small parts
      and their sizes are added up.
  """
  @spec chunks(String.t() | [String.t()], max: pos_integer, size: (String.t() -> non_neg_integer)) ::
          [chunk]
  def chunks(markdown_or_pages, opts \\ []), do: Chunks.split(markdown_or_pages, opts)

  @doc """
  The tables of a converted document, as rows of cells.

  Takes what `chunks/2` does: the pages of `convert_pages/2`, or a string.

      {:ok, pages} = Undoc.convert_pages(binary)

      Undoc.tables(pages)
      #=> [%{rows: [["Item", "Price"], ["Tea", "2.50"]], headings: ["Invoice"], page: 1}]

  The first row is the header. Its cells are empty if the table has none. Cells are
  text as the document shows it: `"1,250.00"`, not a number. A cell merged over
  several columns or rows is in the first one, and the others are empty, but for the
  titles over several columns in a PDF, which are part of the name of each.
  """
  @spec tables(String.t() | [String.t()]) :: [table]
  def tables(markdown_or_pages), do: Chunks.tables(markdown_or_pages)

  @doc """
  What a document says of itself: its title, who wrote it, and when.

      Undoc.metadata(binary)
      #=> {:ok, %{title: "Report", author: "Ada", created_at: ~U[2024-01-31 09:30:00Z], modified_at: nil}}

  What the file doesn't say is `nil`. PDF, Office, OpenDocument, RTF, EPUB, HTML and
  mail can have it, and the other formats give only `nil`. The title and the author of a
  mail are its subject and who sent it.

  Many programs fill these in on their own, so they can be wrong: a title may be the
  name of an old file. Times are in UTC, also when the file has no time zone, and a
  date without a time is at midnight.
  """
  @spec metadata(binary, [option]) :: {:ok, metadata} | {:error, Undoc.Error.t()}
  def metadata(binary, opts \\ []) when is_binary(binary),
    do: attempt(binary, "", options!(opts), &Metadata.read(&1, binary, &2))

  @doc "Like `convert_file/2`, but returns the Markdown or raises `Undoc.Error`."
  @spec convert_file!(Path.t(), [option]) :: String.t()
  def convert_file!(path, opts \\ []), do: path |> convert_file(opts) |> bang()

  @doc "Like `convert/2`, but returns the Markdown or raises `Undoc.Error`."
  @spec convert!(binary, [option]) :: String.t()
  def convert!(binary, opts \\ []), do: binary |> convert(opts) |> bang()

  defp bang({:ok, markdown}), do: markdown
  defp bang({:error, error}), do: raise(error)

  # A mistake in the options is a bug of the caller, so it raises.
  defp options!(opts) do
    opts = Keyword.validate!(opts, [:format, :images, :charset, :password, max_size: @max_size])
    {max_size, opts} = Keyword.pop!(opts, :max_size)
    opts = Keyword.put(opts, :budget, Budget.new(max_size))

    if label = opts[:charset] do
      name = Charset.name(label) || raise ArgumentError, "unknown charset: #{inspect(label)}"
      Keyword.put(opts, :charset, name)
    else
      opts
    end
  end

  # Documents are untrusted input. A converter that trips over a malformed one
  # returns an error instead of taking the caller down.
  defp convert_named(binary, name, opts) do
    attempt(binary, name, opts, fn format, opts ->
      binary |> run(format, opts) |> String.trim()
    end)
  end

  defp attempt(binary, name, opts, convert) do
    format = opts[:format] || detect(binary, name, opts)

    # Each file in an archive has images of its own.
    if format in @containers,
      do: {:ok, large_heap(fn -> convert.(format, opts) end)},
      else: {:ok, large_heap(fn -> Images.remember(opts, &convert.(format, &1)) end)}
  rescue
    error in Undoc.Error -> {:error, error}
    error -> {:error, %Undoc.Error{reason: {:malformed, error}}}
  catch
    :throw, %Undoc.Error{} = error -> {:error, error}
    _kind, reason -> {:error, %Undoc.Error{reason: {:malformed, reason}}}
  end

  # Garbage collection takes two thirds of the time on large files, because the heap
  # is full of what was read, which stays. Starting from a larger heap (8 MB) avoids
  # most of it. The settings of the caller's process are put back at the end.
  defp large_heap(fun) do
    heap = Process.flag(:min_heap_size, 1_000_000)
    binaries = Process.flag(:min_bin_vheap_size, 20_000_000)

    try do
      fun.()
    after
      Process.flag(:min_heap_size, heap)
      Process.flag(:min_bin_vheap_size, binaries)
    end
  end

  defp run(binary, :zip, opts) do
    zip = Zip.open(binary, opts[:budget])

    zip
    |> Zip.names()
    |> Enum.reject(&(String.ends_with?(&1, "/") or String.starts_with?(&1, "__MACOSX/")))
    |> Enum.map(&convert_entry(&1, fn -> Zip.read!(zip, &1) end, opts))
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  # The attachments follow the message, as the files in an archive do.
  defp run(binary, format, opts) when is_map_key(@mail, format) do
    {markdown, files} = @mail[format].read(binary, opts)
    files = if opts[:inside?], do: [], else: files
    files = for {name, data} <- files, do: convert_entry(name, fn -> data end, opts)
    Enum.join([markdown | Enum.reject(files, &(&1 == ""))], "\n\n")
  end

  defp run(binary, format, opts) do
    case @converters do
      %{^format => module} -> module.convert(binary, opts)
      _ -> raise Undoc.Error, reason: :unsupported_format
    end
  end

  # Files that can't be converted are left out, like MarkItDown does. Archives
  # inside archives are too: recursing into them is how zip bombs multiply. Mail
  # in an archive or in other mail is read without its attachments. An `:images`
  # function that fails and the end of the budget are no reason to leave a file out.
  defp convert_entry(name, read, opts) do
    binary = read.()
    opts = Keyword.put(opts, :inside?, true)

    with format when format != :zip <- detect(binary, name, opts),
         {:ok, markdown} <- convert_named(binary, name, Keyword.put(opts, :format, format)) do
      "## File: #{name}\n\n#{markdown}"
    else
      {:error, %{reason: {:images, _}} = error} -> throw(error)
      {:error, %{reason: :too_large} = error} -> throw(error)
      _ -> ""
    end
  rescue
    error in Undoc.Error ->
      if error.reason == :too_large, do: reraise(error, __STACKTRACE__), else: ""

    # A damaged one must not take the rest with it.
    _ ->
      ""
  end

  defp detect("%PDF-" <> _, _name, _opts), do: :pdf
  defp detect("{\\rtf" <> _, _name, _opts), do: :rtf

  defp detect(<<"PK", c, _::binary>> = binary, _name, opts) when c < 9 do
    zip = Zip.open(binary, opts[:budget])
    names = Zip.names(zip)
    office = office(names, Package.main(zip, ""))

    cond do
      office != nil -> office
      "META-INF/container.xml" in names -> :epub
      "mimetype" in names and "content.xml" in names -> open_document(binary, opts)
      true -> :zip
    end
  end

  defp detect(<<0xD0CF11E0A1B11AE1::64, _::binary>> = binary, _name, _opts) do
    names = binary |> Ole.open() |> Ole.names()

    cond do
      "__properties_version1.0" in names -> :msg
      "WordDocument" in names -> :doc
      "Workbook" in names or "Book" in names -> :xls
      # Word, Excel and PowerPoint files with a password.
      "EncryptedPackage" in names -> raise Undoc.Error, reason: :encrypted
      true -> raise Undoc.Error, reason: :unsupported_format
    end
  end

  defp detect(binary, name, opts) do
    # Some servers put an empty line before a PDF.
    if binary =~ ~r/\A\s+%PDF-/, do: :pdf, else: detect_text(binary, name, opts)
  end

  defp detect_text(binary, name, opts) do
    case name |> Path.extname() |> String.downcase() do
      ext when ext in ~w(.html .htm .xhtml) -> :html
      ext when ext in ~w(.csv .tsv) -> :csv
      ".ipynb" -> :ipynb
      ".eml" -> :eml
      _ -> binary |> Text.decode(opts) |> sniff()
    end
  end

  # Some programs give the main part another name, such as "word/document2.xml".
  defp office(names, main) do
    Enum.find_value(
      [docx: "word/document.xml", pptx: "ppt/presentation.xml", xlsx: "xl/workbook.xml"],
      fn {format, part} ->
        other? = Path.dirname(main) == Path.dirname(part) and Path.extname(main) == ".xml"
        if other? or part in names, do: format
      end
    )
  end

  defp open_document(binary, opts) do
    case binary |> Zip.open(opts[:budget]) |> Zip.read("mimetype") do
      "application/vnd.oasis.opendocument.text" <> _ -> :odt
      "application/vnd.oasis.opendocument.spreadsheet" <> _ -> :ods
      "application/vnd.oasis.opendocument.presentation" <> _ -> :odp
      _ -> :zip
    end
  end

  defp sniff(text) do
    # An XML declaration and comments can come first.
    start =
      text |> String.slice(0, 1000) |> String.replace(~r/\A(?>\s+|<\?xml.*?\?>|<!--.*?-->)+/s, "")

    cond do
      start =~ ~r/\A<(!doctype html|html|head|title|meta|body)\b/i -> :html
      start =~ ~r/\A<(rss|feed)\b/ -> :feed
      start =~ ~r/\A{.*"(cells|nbformat)"\s*:/s -> :ipynb
      text |> binary_part(0, min(byte_size(text), 65_536)) |> Eml.message?() -> :eml
      true -> :text
    end
  end
end
