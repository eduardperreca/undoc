# Changelog

## Unreleased

- `Undoc.metadata/2` reads the XMP of PDF files too, for what is not in their `/Info`:
  newer files can have their title, authors and dates only there.

Fixes for what came out wrong in 502 documents that undoc had never seen:

- No text is lost in PDF tables with lines under some of the figures only. What was below
  the last figure of a cell, such as the totals of a report, was left out.
- Characters that disappeared from PDF files are kept: those of fonts made by a program
  (Type 3), the "Ω" of some Greek files, the "ff" of some LaTeX files and the bullets of
  Zapf Dingbats.
- A large title with a shadow comes out once, and not as "TTIITTLLEE".
- Scans with text from OCR, and files with space between the lines, no longer have a title
  on every line.
- The words of a table are apart also when the font doesn't give the width of its letters.
- HTML that starts with `<title>`, `<head>`, `<meta>` or `<body>` is read as HTML.

## 0.15.0

- Word files from 97 to 2003 (`.doc`) are read: headings, formats, nested lists, tables,
  links, footnotes and text boxes, and their title, author and dates. Those of Word 95
  and before are still an `:unsupported_format`.

## 0.14.2

- Letters of the font Symbol are the right ones in Word and RTF files. "15 μg" could come
  out as "15 mg" from RTF, and as "15 g" from Word.
- Fewer drawings and equations of PDF files come out as tables: not when their labels
  mix in one line, or when a square bracket opens in one cell and closes in another.

## 0.14.1

Fixes for what a review of the last versions found.

PDF:

- In a table, a link goes to its own cell when other cells have the same words.
- The links of encrypted files are kept.
- The title of a page with little text is a title again, as in 0.12.
- `:max_size` counts a font once, also when several pages read it at the same time.
- Files are read on OTP 25 again, not only on 26 and later.

RTF:

- A title or an author with a format in it (`\f0`) no longer makes the file fail. Their
  quotes and dashes are kept, and so is text that is there in Unicode too (`\upr`).
- Lists of old programs, such as WordPad, start again at 1, and a note in one of their
  items doesn't end them.
- Nothing is lost from a file that was cut in a table.
- A text box after a table no longer comes before it.
- Links keep the place in the page (`#setup`).

## 0.14.0

- RTF files are read: headings, formats, nested lists, tables, links, footnotes and
  text boxes, in any charset, and their title, author and dates. They used to come out
  as raw RTF codes, with no error. Pictures are left out.
- The web links of PDF files are kept, as `[text](address)`, in titles and tables too.
  An address that goes over two lines is whole again. Links to other pages of the file
  are left as text.

## 0.13.0

- PDFs with many pages are read in about half the time on a computer with 8 cores: the
  pages are read at the same time. They are read one by one, as before, with an `:images`
  function, and in a process with a `:max_heap_size`, so that the limit still holds.
- Files with tags for screen readers are read faster.
- In a PDF with nearly as much text in two sizes, the larger one is no longer a title.

## 0.12.0

PDF tables, from what the [comparison](https://github.com/eduardperreca/undoc/tree/main/bench)
with other converters found:

- Columns of figures with no line between them ("MIN", "MAX") are columns. They used
  to share a cell: `-65 150`.
- Tables on their side are found. They used to come out as text.
- The last rows of a table without lines stay in it when a figure is under two columns.
- `$`, `€` and `£` are in the cell of the figure they belong to, not of the one before.
- A first row of years ("2024", "2025") is the header.
- Drawings that repeat the same labels are no longer tables.
- The text between two tables no longer moves above the first one.

From a review of all the code:

- **Security.** Small files could keep a process busy for hours, or fill the memory past
  `:max_size`: a Word paragraph of many bold pieces, an OpenDocument table that repeats
  its cells, and `Undoc.chunks/2` on a paragraph that goes on over many pages.
- HTML: words in tags with only a space between them (`<b>a</b> <i>b</i>`) were joined.
  Highlighted code keeps its lines and indentation. Lists right inside other lists, and
  tables with a form around their rows, are no longer lost. In a link around a title and
  some text, the title is a heading.
- Word: styles based on a heading are headings, and so are paragraphs with an outline
  level. Links in notes go to the right place. Numbering goes on through content controls,
  and rows that start further right have their cells in the right column.
- Word, PowerPoint and Excel files whose parts have other names than the usual are read.
- PDF: pages that are shown turned have headings, streams with a predictor or with a filter
  given by reference are read, borders drawn as thin shapes make tables, and Greek and
  Cyrillic letters of fonts that only name them are no longer lost.
- PowerPoint charts with groups of categories have the whole name in each row.
- CSV and TSV: a separator inside a name in quotes no longer counts, and a tab wins.
- Notebooks: backticks inside a cell don't end its code.
- Text in UTF-16 goes on after half a character, and mail dates without seconds or with
  a one-digit hour are read.

## 0.11.0

- `Undoc.Jido` is an action for Jido 2: an agent reads documents part by part, only in
  the directories you allow.

## 0.10.0

- `Undoc.tables/1` gives the tables of a converted document as rows of cells, with
  their headings and page.
- `Undoc.metadata/2` gives the title, the author and the dates of PDF, Office,
  OpenDocument, EPUB, HTML and mail files.
- PDF tables without lines stay whole when a row has a single cell, such as the name
  of a group. They used to come out in pieces, with some rows as text.
- In those tables, column names with a number ("SST-2") are part of the header, and
  small raised letters stay on their line.

## 0.9.0

- `Undoc.chunks/2` splits a converted document for embeddings. Each chunk has the
  headings and the pages it comes from. Tables keep their header in every part.
- PDFs no longer lose characters of some fonts: ligatures ("Office" came out as
  "Of ce"), decimal points and signs in formulas (`0.50` came out as `0 50`), bullets,
  accents, and the Symbol and ZapfDingbats fonts.
- PDF tables with lines between the columns only, as in financial reports, get a row
  for each line of figures. They used to come out as one row.
- A footnote or a footer that a PDF draws first no longer moves the text above it
  ahead of the other columns.
- In PDFs, "3.1 Setup" is a level below "3 Results" also when both are set in the
  same size. Titles in small capitals are headings, and words split between the two
  lines of a title are joined.
- PDFs compressed with LZW or RunLength are read. They used to give `:no_text`.
- **Security.** `Undoc.Arcana` could read any file of the server when the bytes of an
  upload were the path of that file. It now reads only documents from a path, and
  nothing from the disk with `binary: true`. See its docs if people you don't trust
  upload files.
- **Security.** Many small files made to take minutes or gigabytes now convert quickly
  or give an error. `:max_size` counts a part each time it is used, and files in an
  archive together. The guides show how to limit memory too.
- XML with more than 256 elements inside each other is `:malformed`, and HTML deeper
  than 200 keeps only its text.
- These files no longer fail as a whole: `.xlsx` with an empty shared string, pages in
  an unknown charset, text that starts with "PK", PDFs after an empty line, and
  archives with a damaged file in them.
- Large spreadsheets convert about three times faster, and PDFs 10 to 30% faster. Files
  with many drawings also take much less memory.
- A word in a PDF table that goes over the line between two cells is no longer cut.
- Durations in spreadsheets (`36:00:00`), CSV with the line ends of old Macs, captions
  of HTML tables, and XHTML without a file name come out right. Pictures in a Word text
  box come out once.

## 0.8.0

- In PDFs with two columns, a table keeps apart from the text beside it.
- Powers of ten keep their exponent in PDF, Word, HTML and EPUB: `3.3 × 10^18`,
  which used to come out as `3.3 × 1018`.
- Figures close to each other in a PDF table get a cell each.
- Text that a PDF draws twice, to look bold, is no longer doubled.
- The names of figures with turned text are not headings, and fewer formulas are
  taken for tables.

## 0.7.0

- Excel files from before 2007 (`.xls`).
- A `:password` option for PDFs that ask for one.
- Chinese, Japanese and Korean PDFs whose fonts carry no Unicode map are read.
- Scans compressed like a fax (CCITT) go to the `:images` function, as TIFF.
- In PDFs, a bold line right above a paragraph is a heading also without a number.
- Large spreadsheets convert about three times faster, and all XML files are read
  with a new parser that takes less time. `undoc` no longer needs `xmerl`.

## 0.6.0

- OpenDocument text, sheets and slides (`.odt`, `.ods`, `.odp`), with footnotes,
  tracked changes, the data of charts and speaker notes.
- Email: `.eml` files and Outlook messages (`.msg`), with their attachments
  converted after the message.
- Text in Cyrillic, Greek, Chinese, Japanese, Korean and other charsets that are not
  Unicode. HTML, XML and email say which one they are in, and for other files there
  is a `:charset` option.
- Curly quotes and the euro sign come out right in Western text that is not Unicode:
  it is now read as Windows-1252 and not Latin-1.
- Office files with a password give the reason `:encrypted`.

## 0.5.0

- An `:images` option: a function that gets each image of a PDF, Word, PowerPoint or
  EPUB file and answers its text, for OCR or a model that describes pictures. It
  reads scanned PDFs too. See the new guide, Images and scans.
- `Undoc.Error` has a new reason, `{:images, term}`, for when that function fails.

## 0.4.1

- Persian in PDFs: the zero-width non-joiner inside words is kept, and digits and
  letters are the Persian ones where the font names the Arabic ones.
- Brackets in Hebrew, Arabic and Persian lines open and close the right way.
- No stray spaces around numbers in those lines.

## 0.4.0

- Tables in PDFs are found also when a title spans several columns above them.
  The title is added to the name of each column.
- A first row of figures is less often taken for the header of its table.
- Words that a hyphen splits at the end of a line are joined.
- Greek letters and symbols come out right with compact (CFF) fonts too.
- The parts of a formula or a diagram are taken for a table less often.
- Guides for the common tasks, and a main page with the public API.

## 0.3.0

- Titles in PDFs become headings. They are found from the size of the text, or
  from bold numbered lines such as "2.1 Setup".
- Lines of different sizes no longer run together in one paragraph.
- Encrypted PDFs that open without a password are read (RC4, AES-128, AES-256).
- Hebrew and Arabic text in PDFs comes out in reading order, not reversed.
- PDFs convert several times faster: a file of 492 pages went from 24 seconds to
  about 3.
- Text outside the visible area of a page, such as printers' notes, is left out.
- LaTeX symbols and Type 3 fonts without a Unicode map come out right more often.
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
