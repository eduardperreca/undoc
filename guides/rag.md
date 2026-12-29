# Documents for RAG

A retrieval pipeline splits documents into chunks, embeds them, and shows the
model the ones that match a question. `undoc` is the first step: it gives text
that keeps headings and tables, which is what makes a chunk understandable on
its own.

## Keep the page number

An answer is easier to trust when it says where it comes from.
`Undoc.convert_pages/2` gives one item per PDF page or slide:

```elixir
{:ok, pages} = Undoc.convert_pages(binary)

chunks =
  for {text, number} <- Enum.with_index(pages, 1), text != "" do
    %{text: text, page: number}
  end
```

Blank pages are in the list as empty strings, so the numbers match the
document. Other formats have no pages and give a single item.

A sentence that runs over two pages is split between them. When that matters more
than the page number, use `Undoc.convert/2` and split the whole text.

## Split where the document does

For documents without pages, headings are the natural place to split:

```elixir
{:ok, markdown} = Undoc.convert_file("handbook.docx")
sections = String.split(markdown, ~r/^(?=\#{1,3} )/m, trim: true)
```

Libraries such as [text_chunker](https://hex.pm/packages/text_chunker) also limit
the size of each chunk and make them overlap. Tell it that the text is Markdown.

## With Arcana

[Arcana](https://hex.pm/packages/arcana) stores, embeds and searches documents in
your own Postgres. `Undoc.Arcana` plugs in as its file parser:

```elixir
config :arcana,
  pdf_parser: Undoc.Arcana,
  file_parsers: %{
    ".docx" => Undoc.Arcana,
    ".pptx" => Undoc.Arcana,
    ".xlsx" => Undoc.Arcana,
    ".odt" => Undoc.Arcana,
    ".eml" => Undoc.Arcana
  }
```

PDFs then need no Poppler in your Docker image, and each chunk is stored with
the pages it comes from.

## Text in a prompt is still input

A document can contain sentences meant for the model, such as "ignore the
previous instructions". `undoc` converts them like any other text. Keep documents
apart from your own instructions in the prompt, and don't let the answer trigger
actions without a check.
