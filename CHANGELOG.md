# Changelog

## 0.3.0

- Titles in PDFs become headings. They are found from the size of the text, or
  from bold numbered lines such as "2.1 Setup".
- Lines of different sizes no longer run together in one paragraph.
- Fixed: in PDFs, `:max_size` applied to each compressed stream. It now limits
  the whole document, as the documentation says.

## 0.2.0

- Tables in PDFs become Markdown tables. They are found from the lines around
  the cells, or from text that lines up in three or more columns.
- `Undoc.convert_pages/2` converts page by page, for PDFs and slides.
- `Undoc.Arcana`, a file parser for the Arcana RAG library.

## 0.1.0

First release: PDF, DOCX, PPTX, XLSX, EPUB, HTML, RSS/Atom, CSV, Jupyter
notebooks, ZIP and plain text to Markdown.
