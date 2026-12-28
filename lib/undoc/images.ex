defmodule Undoc.Images do
  @moduledoc false
  # Asks the function in the `:images` option for the text of a picture.

  # Runs `convert` with options where `:images` remembers its answers, so a
  # picture used a thousand times in a document is read and asked for once.
  def remember(opts, convert) do
    if fun = opts[:images] do
      answers = :ets.new(:undoc_images, [:private])

      try do
        convert.(Keyword.put(opts, :images, {fun, answers}))
      after
        :ets.delete(answers)
      end
    else
      convert.(opts)
    end
  end

  # The text of the image that `key` names in the document, "" for none. `load`
  # gives its bytes, or nil.
  def text(nil, _key, _load), do: ""

  def text({fun, answers}, key, load) do
    case :ets.lookup(answers, key) do
      [{_, text}] ->
        text

      [] ->
        data = load.()
        type = data && media_type(data)
        text = if type, do: ask(fun, %{data: data, media_type: type}), else: ""
        :ets.insert(answers, {key, text})
        text
    end
  end

  # What goes wrong in here is not the fault of the document.
  defp ask(fun, image) do
    case fun.(image) do
      nil -> ""
      text when is_binary(text) -> if String.valid?(text), do: String.trim(text), else: bad(text)
      other -> bad(other)
    end
  rescue
    error -> reraise Undoc.Error, [reason: {:images, error}], __STACKTRACE__
  catch
    _kind, reason -> raise Undoc.Error, reason: {:images, reason}
  end

  defp bad(answer) do
    raise ArgumentError, "expected UTF-8 text or nil, got: #{inspect(answer)}"
  end

  # From the bytes, since file names can be wrong and most models check. Drawings
  # (SVG, EMF, WMF) are not here: neither OCR nor models take them.
  defp media_type(<<0xFF, 0xD8, 0xFF, _::binary>>), do: "image/jpeg"
  defp media_type(<<0x89, "PNG\r\n", 0x1A, "\n", _::binary>>), do: "image/png"
  defp media_type("GIF8" <> _), do: "image/gif"
  defp media_type(<<"RIFF", _::32, "WEBP", _::binary>>), do: "image/webp"
  defp media_type(<<"BM", _size::32, 0::32, _::binary>>), do: "image/bmp"
  defp media_type(<<"II*", 0, _::binary>>), do: "image/tiff"
  defp media_type(<<"MM", 0, "*", _::binary>>), do: "image/tiff"
  defp media_type(_), do: nil
end
