# Documents for RAG

A retrieval pipeline splits documents into chunks, embeds them, and shows the
model the ones that match a question. `undoc` is the first step: it gives text
that keeps headings and tables, which is what makes a chunk understandable on
its own.

## Split the document

`Undoc.chunks/2` splits it where its sections and paragraphs end:

```elixir
{:ok, pages} = Undoc.convert_pages(binary)

for chunk <- Undoc.chunks(pages) do
  chunk.text      #=> "## 3.1 Results\n\nThe second model..."
  chunk.headings  #=> ["Annual report", "3 Tests", "3.1 Results"]
  chunk.pages     #=> 4..5
end
```

- **Pages** let an answer say where it comes from. Only PDFs and slides have them:
  other formats give a single item, so their chunks all say `1..1`. Pass the string
  of `Undoc.convert/2` to get `nil` instead.
- **Headings** tell what a passage is about when it doesn't say so itself. Many
  pipelines embed them with the text:

  ```elixir
  Enum.join(chunk.headings, " > ") <> "\n\n" <> chunk.text
  ```

- **A long table** is cut between rows, and each part has the header.
- **A paragraph over two pages** is put back together.

A chunk has 2000 characters at most. To count tokens, give the limit and a function
that measures a text:

```elixir
Undoc.chunks(pages, max: 512, size: &MyApp.Tokenizer.count/1)
```

Chunks don't overlap, since they end where the text does. If your retrieval needs
that, [text_chunker](https://hex.pm/packages/text_chunker) can do it: tell it that
the text is Markdown.

## Tables and dates

`Undoc.tables/1` takes the same pages and gives each table as rows of cells, with
its headings and page. Use it to put the figures in a database, where a query
answers better than a search by meaning.

`Undoc.metadata/2` gives the title, the author and the dates of the file, to filter
the search or to show with the source. They can be wrong, since many programs fill
them in on their own.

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
