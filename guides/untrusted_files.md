# Files you don't trust

A document from a stranger is input like any other. This is what `undoc` does
about it, and what is left to you.

## What the library does

- **Compressed data has a limit.** Office files, EPUB, ZIP and most PDFs are
  compressed, and a small file can expand to gigabytes. `undoc` stops at
  `:max_size`, 256 MiB by default, counting what really comes out and not the
  size the file declares. The result is `reason: :too_large`.
- **Archives inside archives are skipped.** They are how zip bombs multiply. So are
  archives attached to email, and the attachments of attached email.
- **XML entities are refused**, so a file can't use them to read your disk or to
  expand without end.
- **Nothing is fetched.** Links to pages and images are never opened.
- **Damaged files are errors.** `Undoc.convert/2` returns
  `{:error, %Undoc.Error{}}` instead of taking your process down.

## What is left to you

**Time.** A valid file can still be slow to read. Run the conversion in a task
with a timeout, as in [Uploads in Phoenix](phoenix_uploads.md).

**Memory.** `:max_size` counts the bytes of the file once they are expanded. The
memory to read them is more: up to 25 times as much for XML, and hundreds of times for
a page of a PDF that is full of text. For uploads from strangers set `:max_heap_size`
in the task too, as in the same guide. The pages of a PDF are read in several processes
at once, but one by one in yours if it has that limit, which would otherwise hold for each
of them and not for the whole file. The limit doesn't count the objects and the fonts of a
PDF, which are kept in an ETS table until the end: leave some room for them. And choose a
`:max_size` that fits your server and the number of conversions that run at once:

```elixir
Undoc.convert(binary, max_size: 50_000_000)
```

**Concurrency.** Put conversions in a queue with a limit, such as an Oban queue,
instead of starting one for each request.

**Images.** An [`:images`](images.md) function gets the bytes that are in the
document, within `:max_size` but not checked any further. A document can hold
thousands of images, and a small one can open to a huge picture: count the calls,
and set limits in the program that reads them.

**The output.** The Markdown contains what the author wrote. Sanitize it before
you show it as HTML, and treat it as data in a prompt.

## Reporting a problem

If a file makes `undoc` raise, hang, or use far more memory than `:max_size`,
please report it. If the problem could be used against others, write in the issue
only that you found one, without the file.
