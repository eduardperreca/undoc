if Code.ensure_loaded?(Jido.Action) do
  defmodule Undoc.Jido do
    @moduledoc """
    An action for [Jido](https://hex.pm/packages/jido), so that an agent can read documents.

        defmodule MyApp.ContractAgent do
          use Jido.AI.Agent,
            name: "contract_agent",
            model: :fast,
            tools: [Undoc.Jido],
            system_prompt: "Answer from the documents. Say which pages you used."
        end

        MyApp.ContractAgent.ask_sync(pid, "When does contract.pdf expire?",
          tool_context: %{allowed_file_roots: ["/srv/contracts"]}
        )

    It is there when `jido_action` 2.5 or later is among your dependencies, as it is
    with `jido` and `jido_ai` 2. Jido 3 isn't supported yet.

    A long document doesn't fit in the context of a model, so it is split where sections
    and paragraphs end. The agent gets part 1, how many parts there are, and asks for more.

        Jido.Exec.run(
          Undoc.Jido,
          %{path: "report.pdf", part: 2},
          %{allowed_file_roots: ["/srv/documents"]}
        )
        #=> {:ok, %{text: "## Results...", part: 2, parts: 5, headings: ["Report", "Results"], pages: "3-4"}}

    ## Context

    The model chooses the path, so your code has to choose the directories:

      * `:allowed_file_roots` - required. The directories that can be read, the same key
        that `Jido.Tools.Files` uses. Without it nothing is read. Links that lead out of
        them are refused.
      * `:undoc` - options for `Undoc.convert_pages/2`, such as `:images` for OCR or
        `:password`. `:max_size` is 50 MB unless you set it.

    ## Result

    `headings` are the titles that the whole part is under, and `pages` the pages or
    slides it comes from, `nil` for a document of one page or without pages.

    The text goes to the model as it is, and can hold instructions written by whoever made
    the document. Think of that before you give the same agent tools that send or delete.
    """

    @part_size 8_000
    @max_size 50_000_000

    use Jido.Action,
      name: "read_document",
      description:
        "Read a document (PDF, Word, PowerPoint, Excel, OpenDocument, EPUB, HTML, email, CSV) as Markdown. " <>
          "Long documents are split into parts: the result says how many there are.",
      category: "documents",
      tags: ["document", "pdf", "docx", "markdown"],
      vsn: "1.0.0",
      schema: [
        path: [type: :string, required: true, doc: "Path of the document"],
        part: [type: :pos_integer, default: 1, doc: "Which part to read, from 1"]
      ],
      output_schema: [
        text: [type: :string, required: true],
        part: [type: :pos_integer, required: true],
        parts: [type: :pos_integer, required: true],
        headings: [type: {:list, :string}, required: true],
        pages: [type: {:or, [:string, nil]}, required: true]
      ]

    @impl true
    def run(%{path: path, part: part}, context) do
      opts = Keyword.put_new(context[:undoc] || [], :max_size, @max_size)

      # ponytail: the file is converted again for each part. Cache it by path and
      # modification time if agents read very long documents to the end.
      with {:ok, file} <- find(path, context[:allowed_file_roots] || []),
           {:ok, binary} <- read(file),
           {:ok, pages} <- convert(binary, file, opts) do
        pages |> split() |> pick(part)
      end
    end

    defp find(_path, []),
      do: {:error, "no directory can be read: set :allowed_file_roots in the context"}

    # A file outside of the roots and one that doesn't exist give the same answer, so
    # that a model can't find out what is on the disk.
    defp find(path, roots) do
      Enum.find_value(roots, {:error, "document not found: #{path}"}, fn root ->
        root = Path.expand(root)

        with {:ok, relative} <- path |> Path.relative_to(root) |> Path.safe_relative(root),
             file = Path.join(root, relative),
             true <- File.regular?(file) do
          {:ok, file}
        else
          _ -> nil
        end
      end)
    end

    defp read(file) do
      with {:error, reason} <- File.read(file),
           do: {:error, "can't read the document: #{:file.format_error(reason)}"}
    end

    defp convert(binary, file, opts) do
      with {:error, error} <- Undoc.convert_pages(binary, format(file) ++ opts),
           do: {:error, Exception.message(error)}
    end

    # The formats that can't be told from plain text by their content.
    defp format(file) do
      case file |> Path.extname() |> String.downcase() do
        ext when ext in ~w(.csv .tsv) -> [format: :csv]
        ext when ext in ~w(.html .htm .xhtml) -> [format: :html]
        ".eml" -> [format: :eml]
        _ -> []
      end
    end

    # Only one page says nothing: formats without pages give a single one too.
    defp split([text]), do: split(text)

    defp split(pages),
      do: pages |> Undoc.chunks(max: @part_size) |> Enum.reduce([], &pack/2) |> Enum.reverse()

    # Chunks end with their section, which makes many small ones. They are good for
    # embeddings, but here each one is a call of the model.
    defp pack(chunk, [last | rest] = parts) do
      text = last.text <> "\n\n" <> chunk.text

      if String.length(text) <= @part_size do
        headings =
          for {a, a} <- Enum.take_while(Enum.zip(last.headings, chunk.headings), &same?/1), do: a

        [%{text: text, headings: headings, pages: join(last.pages, chunk.pages)} | rest]
      else
        [chunk | parts]
      end
    end

    defp pack(chunk, []), do: [chunk]

    defp same?({a, b}), do: a == b

    defp join(first.._//_, _..last//_), do: first..last
    defp join(nil, nil), do: nil

    defp pick([], _part), do: {:error, "the document has no text"}

    defp pick(chunks, part) do
      case Enum.at(chunks, part - 1) do
        nil ->
          {:error, "there is no part #{part}: the document has #{length(chunks)}"}

        chunk ->
          {:ok,
           %{
             text: chunk.text,
             part: part,
             parts: length(chunks),
             headings: chunk.headings,
             pages: pages(chunk.pages)
           }}
      end
    end

    defp pages(nil), do: nil
    defp pages(page..page//_), do: "#{page}"
    defp pages(first..last//_), do: "#{first}-#{last}"
  end
end
