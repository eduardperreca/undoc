# Getting started

This guide converts a first file, shows what can go wrong, and explains how the
format is chosen.

## Install

```elixir
# mix.exs
{:undoc, "~> 0.10"}
```

There is nothing else to install: no Python, no system package, no NIF to
compile.

## Convert a file

```elixir
{:ok, markdown} = Undoc.convert_file("report.docx")
```

If you already have the bytes, from an upload or an object store, pass them
directly:

```elixir
{:ok, markdown} = Undoc.convert(binary)
```

Both have a version that raises, for scripts: `Undoc.convert_file!/2` and
`Undoc.convert!/2`.

## Which format is it?

`undoc` looks at the content, not at the name, so a PDF called `download.bin` is
still read as a PDF. A few formats can't be told from their content:

- **CSV and TSV** look like plain text. `Undoc.convert_file/2` uses the
  extension. With `Undoc.convert/2`, say so:

  ```elixir
  Undoc.convert("name,qty\npen,2", format: :csv)
  ```

- **HTML fragments** without an `<html>` tag look like text too. Pass
  `format: :html`.

Text that is not in Unicode is read as Windows-1252, unless the document says
something else, as most HTML, XML and email does. For the rest there is an option:

```elixir
Undoc.convert_file("old.csv", charset: "shift_jis")
```

It counts only for text that is not valid UTF-8, so it is safe to set it for all the
files of a customer.

The names of all formats are in `t:Undoc.format/0`.

## When it fails

A conversion returns `{:error, %Undoc.Error{}}`. The `:reason` says what to do
next:

```elixir
case Undoc.convert(binary) do
  {:ok, markdown} -> {:ok, markdown}
  {:error, %Undoc.Error{reason: :encrypted}} -> {:error, "This file needs a password."}
  {:error, %Undoc.Error{reason: :no_text}} -> {:error, "This looks like a scan."}
  {:error, %Undoc.Error{} = error} -> {:error, Exception.message(error)}
end
```

If you have the password of a PDF, pass it as `password: "..."`. A wrong one gives
`:encrypted` again. Office files with a password can't be opened.

Damaged files are an error as well: `reason: {:malformed, term}`. The functions
without a `!` don't raise because of what is in a document.

## From the shell

```sh
mix escript.install hex undoc
undoc report.docx > report.md
```

## Next

- [Uploads in Phoenix](phoenix_uploads.md)
- [Documents for RAG](rag.md)
- [What to expect from PDFs](pdf.md)
- [Images and scans](images.md)
