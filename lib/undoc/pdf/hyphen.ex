defmodule Undoc.Pdf.Hyphen do
  @moduledoc false
  # Joins words that a hyphen splits at the end of a line. Whether the hyphen
  # belongs to the word ("well-\nknown") is looked up in the rest of the
  # document: how it writes the word elsewhere decides.

  # A word is tried from its start only, or a long one takes the square of its length.
  @split ~r/(-?)(?<!\p{L})(\p{L}+)-\n(\p{Ll}+|(?<=\p{Lu}-\n)\p{Lu}+)/u

  def join(pages) do
    pages = Enum.map(pages, &String.replace(&1, "\u00AD\n", ""))
    splits = Enum.flat_map(pages, &Regex.scan(@split, &1))

    if splits == [] do
      pages
    else
      known = known(pages, splits)
      Enum.map(pages, &join(&1, known))
    end
  end

  defp join(page, known) do
    Regex.replace(@split, page, fn _, before, first, second ->
      before <> first <> hyphen(before, first, second, known) <> second
    end)
  end

  defp hyphen(before, first, second, known) do
    cond do
      MapSet.member?(known, String.downcase(first <> second)) -> ""
      MapSet.member?(known, String.downcase(first <> "-" <> second)) -> "-"
      # "state-of-" goes on with a hyphen.
      before == "-" -> "-"
      # "GPT-NEO" is as likely as a word.
      second =~ ~r/\A\p{Lu}/u -> "-"
      true -> ""
    end
  end

  # Which of the possible forms the document has inside a line.
  defp known(pages, splits) do
    wanted =
      for [_, _, first, second] <- splits,
          form <- [first <> second, first <> "-" <> second],
          into: MapSet.new(),
          do: String.downcase(form)

    # Most words come back many times, and looking at each once is faster.
    for text <- pages |> Enum.flat_map(&String.split/1) |> Enum.uniq(),
        # A word, and the one after a hyphen if there is one.
        [first | rest] <- Regex.scan(~r/\p{L}+(?=(-\p{L}+)?)/u, text),
        word <- [first | Enum.map(rest, &(first <> &1))],
        word = String.downcase(word),
        MapSet.member?(wanted, word),
        into: MapSet.new(),
        do: word
  end
end
