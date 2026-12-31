# Images and scans

`undoc` doesn't read what is in a picture. With the `:images` option you give it a
function that does, such as an OCR program or a model that describes pictures, and
its answers become part of the Markdown.

## The function

It gets a map with the `:data` of an image file and its `:media_type`, and answers
with text:

```elixir
Undoc.convert_file("slides.pptx",
  images: fn %{data: data, media_type: "image/" <> _ = type} ->
    MyApp.Vision.describe(data, type)
  end
)
```

In Word, PowerPoint, OpenDocument and EPUB files the text goes right after the image:

```markdown
![Sales by year](image2.png)

A bar chart. Sales grow every year from 2019 to 2024.
```

In PDFs, where images have no name, there is only the text, at the place of the
image. It is copied as it is, so it can be Markdown.

- **`nil` or an empty text** leave the output as it is without the option. Use them
  to skip an image, for example one of a few bytes.
- **When the function raises**, exits, throws or gives anything else, the conversion
  stops with `{:error, %Undoc.Error{reason: {:images, term}}}`, where `term` is the
  exception or the reason. To go on without that image, rescue the error in the
  function and answer `nil`.
- **An image used many times** in a document is asked for once, and its text goes
  everywhere it is used. A PDF page has it once.

The function runs in the process that converts, one image at a time.

## Scanned PDFs

A page of a scan is a picture, so it works the same way. This runs Tesseract on the
files that have no text, and only on those:

```elixir
defmodule MyApp.Scans do
  def to_markdown(binary) do
    with {:error, %Undoc.Error{reason: :no_text}} <- Undoc.convert(binary) do
      Undoc.convert(binary, images: &ocr/1)
    end
  end

  defp ocr(%{data: data}) do
    path = Path.join(System.tmp_dir!(), "scan-#{System.unique_integer([:positive])}")
    File.write!(path, data)

    try do
      {text, 0} = System.cmd("tesseract", [path, "stdout"])
      text
    after
      File.rm(path)
    end
  end
end
```

Trying without the option first matters: many scans have a hidden layer of text from
an earlier OCR, and asking for the images too would give the text twice.

`Undoc.convert_pages/2` takes the option as well, to keep the page numbers. If no
image gives a text and there is none on the pages, the reason is still `:no_text`.

Pixels that are not a JPEG count for `:max_size` in full: a page scanned in colour at
300 dpi is about 26 MB. Raise the limit for long scans that give `:too_large`.

## What is left out

The function is not called for these, and the output is that of no option:

- **PDF images** in JBIG2 or JPEG 2000, which `undoc` can't decode. Some black
  and white scans use the first. Those in CCITT (fax) are given as TIFF, but for a few
  rare variants. The same goes for pixels in CMYK or
  spot colours, for images written inside the page content, and for indexed colours
  in some encrypted files.
- **Drawings**: SVG, EMF and WMF.
- **Images the Markdown doesn't name**: backgrounds, slide layouts, headers and
  footers, and the cover of an EPUB when it is inside an `<svg>`. Those in Word
  footnotes are named, but have no text either.
- **Images in HTML, Excel, RTF, old Word files and other formats.** Links are never followed.

Transparency, rotation and cropping set by the document are not applied: the image
is as it is stored. A scan stored in strips comes one strip at a time.
