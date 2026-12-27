defmodule Undoc.CLI do
  @moduledoc false

  def main([path]) when path not in ["-h", "--help"] do
    case Undoc.convert_file(path) do
      {:ok, markdown} ->
        :io.setopts(encoding: :unicode)
        IO.puts(markdown)

      {:error, error} ->
        IO.puts(:stderr, "undoc: #{path}: #{Exception.message(error)}")
        System.halt(1)
    end
  end

  def main(_args), do: IO.puts("Usage: undoc FILE > out.md")
end
