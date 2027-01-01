# Roadmap

What comes next, in order. Dates are left out on purpose. A file that comes out
wrong moves its fix up: please open an issue with it, or with one page of it.

## 0.4: tables and text in PDFs (done)

- [x] Tables below titles that span several columns, with the titles in the header
- [x] Fewer formulas and diagrams taken for tables
- [x] Words split by a hyphen at the end of a line
- [x] Symbols of LaTeX files with compact (CFF) fonts
- [x] Titles over many columns named for all of them, not only the nearest

## 0.5: images (done)

- [x] `:images` option: a function that gets each image and answers its text, for
      OCR or a model that describes pictures
- [x] The same function for scanned pages, which have no text today
- [x] Images of Word, PowerPoint and EPUB files too

## 0.6: more formats (done)

- [x] OpenDocument text, sheets and slides (`.odt`, `.ods`, `.odp`)
- [x] Outlook messages (`.msg`) and `.eml`
- [x] Text files that are not UTF-8

## 0.7: old and large files (done)

- [x] Excel 97 (`.xls`)
- [x] Faster large spreadsheets
- [x] Chinese and Japanese PDF fonts that rely on predefined encodings
- [x] A `:password` option for encrypted PDFs
- [x] Scans in CCITT for the `:images` function

## 0.8: tables in papers (done)

- [x] Tables beside a column of text
- [x] Exponents in powers of ten
- [x] Text drawn twice

## 0.9: ready for LLMs (done)

- [x] `Undoc.chunks/2`: pieces for embeddings, with their headings and pages
- [x] No character lost to fonts with ligatures, symbols or incomplete maps
- [x] Financial reports with lines between the columns only
- [x] Titles in small capitals, and levels from the numbers of the sections

## 0.10: data, not only text (done)

- [x] The tables of a document as rows ([#9](https://github.com/eduardperreca/undoc/issues/9))
- [x] Title, author and dates ([#8](https://github.com/eduardperreca/undoc/issues/8))
- [x] Tables without lines that have rows with a single cell ([#5](https://github.com/eduardperreca/undoc/issues/5))
- [x] Faster large spreadsheets ([#7](https://github.com/eduardperreca/undoc/issues/7))

## 0.11 to 0.13: agents, tables and speed (done)

- [x] `Undoc.Jido`, an action to read documents from Jido agents
- [x] A public comparison with other converters that anyone can run ([#10](https://github.com/eduardperreca/undoc/issues/10))
- [x] Close columns of numbers, and tables on their side
- [x] Pages of a PDF read at the same time

## 0.14: nothing lost without a word (done)

- [x] RTF files, which came out as raw codes ([#19](https://github.com/eduardperreca/undoc/issues/19))
- [x] The links of PDF files ([#21](https://github.com/eduardperreca/undoc/issues/21))

## 0.15: old Word files (done)

- [x] Drawings and equations taken for tables ([#22](https://github.com/eduardperreca/undoc/issues/22))
- [x] Word 97 (`.doc`) ([#20](https://github.com/eduardperreca/undoc/issues/20))

## Later

- [ ] Tables in pages with three columns of text or more ([#6](https://github.com/eduardperreca/undoc/issues/6))
- [ ] Scans in JBIG2, which needs a decoder ([#23](https://github.com/eduardperreca/undoc/issues/23))
- [ ] Title and dates of PDF files that have only XMP ([#24](https://github.com/eduardperreca/undoc/issues/24))

## 1.0

- [ ] No change to the API for two releases
