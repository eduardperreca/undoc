# Changelog

## Unreleased

- Titles in PDFs become headings, found from the size of the text.

## 0.2.0

- Tables in PDFs become Markdown tables. They are found from the lines around
  the cells, or from text that lines up in three or more columns.
- `Undoc.convert_pages/2` converts page by page, for PDFs and slides.
- `Undoc.Arcana`, a file parser for the Arcana RAG library.

## 0.1.0

First release: PDF, DOCX, PPTX, XLSX, EPUB, HTML, RSS/Atom, CSV, Jupyter
notebooks, ZIP and plain text to Markdown.
