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

## Later

- [ ] Tables in pages with three columns of text or more
- [ ] Scans in JBIG2, which needs a decoder

## 1.0

- [ ] No change to the API for two releases
- [ ] A public comparison with MarkItDown and pdftotext that anyone can run
