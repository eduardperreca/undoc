defmodule Undoc.Error do
  @moduledoc """
  Why a conversion failed.

  `:reason` is one of:

    * `:unsupported_format` - not a document this library reads.
    * `:encrypted` - a file that needs a password to open.
    * `:no_text` - a PDF with no text layer, usually a scan that needs OCR. See
      [Images and scans](images.md).
    * `:too_large` - the file expands past the `:max_size` option.
    * `{:malformed, term}` - the file is damaged.
    * `{:images, term}` - the function in the `:images` option raised, exited, threw,
      or gave something else than text or `nil`. `term` is the exception or reason.
    * a `t:File.posix/0` such as `:enoent`, from `Undoc.convert_file/2`.
  """

  defexception [:reason]

  @type t :: %__MODULE__{reason: atom | {:malformed, term} | {:images, term}}

  @impl true
  def message(%{reason: :unsupported_format}), do: "unsupported file format"
  def message(%{reason: :encrypted}), do: "the document is encrypted"
  def message(%{reason: :no_text}), do: "the PDF has no text layer (a scan?)"
  def message(%{reason: :too_large}), do: "the document expands past :max_size"
  def message(%{reason: {:malformed, _}}), do: "the document is malformed"

  def message(%{reason: {:images, reason}}) do
    reason = if is_exception(reason), do: Exception.message(reason), else: inspect(reason)
    "the :images function failed: " <> reason
  end

  def message(%{reason: posix}), do: "can't read the file: #{:file.format_error(posix)}"
end
