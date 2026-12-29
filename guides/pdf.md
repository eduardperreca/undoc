# What to expect from PDFs

A PDF describes where to draw characters, not what they mean. There are no
paragraphs, headings or tables in most files, so `undoc` works them out from
positions, fonts and lines. This guide explains the rules, to help you tell what
will work with your documents.

## Reading order

Text is grouped in columns and read one column after the other, the way a person
would. Lines of Hebrew, Arabic and Persian come out in reading order. Words split by a
hyphen at the end of a line are joined, unless the document writes that word with
the hyphen elsewhere.

## Headings

A line is a heading when its font is larger than that of the text, or when it is
bold and either starts with a number, such as "2.1 Setup", or is right above a
paragraph. Other bold lines, such as labels, stay text.

## Tables

There are two ways to find a table:

- **From the lines around the cells.** Merged cells and wrapped text are handled.
- **From text that lines up** in three or more columns, when there are no lines.

A table in one column of a page is kept apart from the text in the other column.
With three columns of text or more, they can still mix.

Titles above the columns go in the header. One that covers several columns is
repeated for each: "BLEU" above "EN-DE" and "EN-FR" gives `BLEU EN-DE` and
`BLEU EN-FR`. When a table has no header that can be recognised, it gets an empty
one, because Markdown requires it.

Expect mistakes with diagrams full of boxes, lists of authors set in columns, and
tables whose columns touch each other. What isn't recognised as a table comes out
as lines of text.

## Exponents

A small raised number after "10" is a power, and comes out as `10^19`. Other raised
numbers may be footnotes, so they come out as they are: `x2`.

## Files that can't be read

| Reason | Meaning |
| --- | --- |
| `:no_text` | The pages are pictures, usually a scan. There is no OCR, but [you can add one](images.md) |
| `:encrypted` | It asks for a password. Pass it with the `:password` option. Files that are encrypted but open without one are read |
| `{:malformed, term}` | The file is damaged |

Fonts that don't say which characters they draw are read when they follow one of the
usual encodings, as most Chinese, Japanese and Korean ones do. A file where no font
does gives `:no_text` too.

## Speed

A 492-page PDF takes about 3 seconds on an M-series laptop, and the PostgreSQL
manual, with 3,120 pages, about 14.

## When a file comes out wrong

Please [open an issue](https://github.com/eduardperreca/undoc/issues) with the
file, or with one page of it. Most rules above come from a real document that
didn't work.
