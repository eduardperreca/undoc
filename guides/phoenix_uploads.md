# Uploads in Phoenix

Converting what a user uploads takes three decisions: how large a file may be,
how long a conversion may take, and what to tell the user when it fails.

## A conversion with limits

`:max_size` limits what a compressed file can expand to. It doesn't limit time, and
memory only in part: what is made from a page can take a hundred times its size. So
run the conversion in a task that you can stop, and that stops by itself when it takes
too much memory. It needs `{Task.Supervisor, name: MyApp.Tasks}` in your application,
so that it can die alone:

```elixir
defmodule MyApp.Documents do
  @timeout :timer.seconds(30)
  # 1 GB, in words of 8 bytes.
  @max_heap %{size: 125_000_000, kill: true, include_shared_binaries: true}

  def to_markdown(binary) do
    task =
      Task.Supervisor.async_nolink(MyApp.Tasks, fn ->
        Process.flag(:max_heap_size, @max_heap)
        Undoc.convert(binary, max_size: 50_000_000)
      end)

    case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, markdown}} -> {:ok, markdown}
      {:ok, {:error, error}} -> {:error, message(error)}
      {:exit, _killed} -> {:error, "The document takes too much memory."}
      nil -> {:error, "The document takes too long to read."}
    end
  end

  defp message(%Undoc.Error{reason: :encrypted}), do: "The document has a password."
  defp message(%Undoc.Error{reason: :no_text}), do: "The PDF is a scan, with no text in it."
  defp message(%Undoc.Error{reason: :too_large}), do: "The document is too large."
  defp message(%Undoc.Error{reason: :unsupported_format}), do: "This format isn't supported."
  defp message(%Undoc.Error{}), do: "The document is damaged."
end
```

## In a LiveView

```elixir
def mount(_params, _session, socket) do
  {:ok,
   socket
   |> assign(markdown: nil)
   |> allow_upload(:document,
     accept: ~w(.pdf .docx .pptx .xlsx),
     max_file_size: 20_000_000
   )}
end

def handle_event("save", _params, socket) do
  results =
    consume_uploaded_entries(socket, :document, fn %{path: path}, _entry ->
      {:ok, path |> File.read!() |> MyApp.Documents.to_markdown()}
    end)

  case results do
    [{:ok, markdown}] -> {:noreply, assign(socket, markdown: markdown)}
    [{:error, message}] -> {:noreply, put_flash(socket, :error, message)}
    [] -> {:noreply, socket}
  end
end
```

The uploaded file has a temporary name without an extension. That doesn't matter
for the formats above, which are recognised from their content. If you accept
CSV, take the format from `entry.client_name`:

```elixir
opts = if Path.extname(entry.client_name) == ".csv", do: [format: :csv], else: []
```

The LiveView waits while the file is converted. For large files, read the bytes
in `consume_uploaded_entries/3` and convert them in a job or with
`start_async/3`.

## Showing the result

The Markdown holds text written by whoever made the document. If you turn it into
HTML, sanitize that HTML, as you would with a comment typed by a user.
