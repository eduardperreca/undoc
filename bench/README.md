# Comparison

undoc next to four other ways to get Markdown out of a document, on 13 PDFs and 6 Office files anyone can download.

| Checks passed | undoc | pymupdf4llm | xberg, layout | xberg | MarkItDown |
| --- | --- | --- | --- | --- | --- |
| **PDFs** | **81/90** | **79/90** | **72/90** | **67/90** | **27/90** |
| new files | 62/70 | 59/70 | 55/70 | 52/70 | 20/70 |
| seen files | 19/20 | 20/20 | 17/20 | 15/20 | 7/20 |
| table rows | 31/39 | 31/39 | 30/39 | 24/39 | 15/39 |
| headings | 22/22 | 22/22 | 18/22 | 18/22 | 0/22 |
| order | 10/10 | 10/10 | 9/10 | 10/10 | 5/10 |
| sentences | 12/13 | 11/13 | 9/13 | 9/13 | 4/13 |
| list items | 6/6 | 5/6 | 6/6 | 6/6 | 3/6 |
| **Office files** | **20/20** | not run | not run | **20/20** | **16/20** |
| Time for the PDFs | 2.5 s | 85 s | about 270 s | 2.7 s | 32 s |

On these PDFs undoc and pymupdf4llm are level. pymupdf4llm and xberg's layout setting run machine learning models. undoc doesn't, and has no native code.

Times are for all 13 PDFs, 467 pages, one after the other on an Apple M1, without the time to start the program. The one for xberg's layout setting was taken once, with other work running.

## What is checked

`checks.py` has 90 checks for the PDFs and 20 for the Office files: a table row with every value in its own cell, a heading, an order of phrases, a sentence, a list item. They were written from images of the pages and [committed](https://github.com/eduardperreca/undoc/commits/main/bench/checks.py) before any of the tools was run.

Three PDFs were used while undoc was being written ("seen"). The other ten and the Office files were not ("new").

After the first run:

- one Office check was corrected and one was dropped, because the previews they were written from had been misread;
- the scoring was changed to read `<br>` as a space and to ignore a space left after emphasis. That gave pymupdf4llm 3 more checks and changed nothing for the others.

No check on a PDF was changed. One of them, on RFC 9110, fails for every tool: a line ends in `request/` and they all leave a space or a line break after it.

## What undoc 0.11.0 got wrong

- Close columns of numbers ended up in one cell. In the NE555 datasheet, `MIN` and `MAX` became `–65 150`.
- A table on its side came out as lines of text (the Fed projections). xberg gets all of these rows right.
- Rows were left out of the table they belong to: the last two of a table in Attention Is All You Need, and two in the Apple results.
- Drawings with aligned labels became tables, in the YOLO and Bitcoin papers. No check covers this.

0.12.0 fixes these, except the drawing in the YOLO paper, and passes 89 of the 90 PDF checks. **Don't compare that number with the table above:** these files were used to make the fixes, so none of them is new to undoc any more.

## What this does not tell you

It is a small set of files, in English, picked by the author of undoc. A difference of a few checks means nothing. There are no scans, no right-to-left text and nothing with three or more columns of text ([#6](https://github.com/eduardperreca/undoc/issues/6)).

## Settings

| Tool | Version | Settings |
| --- | --- | --- |
| undoc | 0.11.0 | defaults |
| MarkItDown | 0.1.10 | defaults |
| xberg (was kreuzberg) | 1.5.5 | Markdown output, no cache |
| xberg, layout | 1.5.5 | the same, with its layout and table models |
| pymupdf4llm | 2.3 | defaults, OCR off |

## Run it

```sh
python3.12 -m venv venv
venv/bin/pip install "markitdown[pdf,docx,pptx,xlsx,xls]==0.1.10" xberg==1.5.5 pymupdf4llm==2.3
python3 bench/checks.py files
mix run bench/convert.exs files out
venv/bin/python bench/convert.py markitdown files out   # or xberg, xberg-layout, pymupdf4llm
python3 bench/score.py out --failed
```
