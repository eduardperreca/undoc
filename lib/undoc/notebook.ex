defmodule Undoc.Notebook do
  @moduledoc false

  def convert(binary, _opts) do
    notebook = JSON.decode!(binary)
    metadata = notebook["metadata"] || %{}

    language =
      get_in(metadata, ["kernelspec", "language"]) ||
        get_in(metadata, ["language_info", "name"]) || "python"

    Enum.map_join(notebook["cells"], "\n\n", fn cell ->
      source = cell["source"] |> List.wrap() |> Enum.join()

      case cell["cell_type"] do
        "markdown" -> source
        "code" -> "```#{language}\n#{source}\n```"
        _ -> "```\n#{source}\n```"
      end
    end)
  end
end
