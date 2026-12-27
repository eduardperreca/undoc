defmodule Undoc.Pdf.Bidi do
  @moduledoc false
  # A PDF places Hebrew and Arabic letters where they are seen, most often from
  # the left. This puts the runs of one line back in the order they are read.
  # It is the reverse of the Unicode bidirectional algorithm, simplified: the
  # direction of a line is the one most of its letters have.

  @letter ~r/\p{L}/u

  # Whether it holds a Hebrew or Arabic letter. Written without a regex because
  # it runs for every letter of a document. Digits and marks don't count.
  def rtl?(<<c::utf8, rest::binary>>) when c < 0x5D0, do: rtl?(rest)
  def rtl?(<<c::utf8, _::binary>>) when c in 0x5D0..0x5F4 or c in 0x620..0x64A, do: true
  def rtl?(<<c::utf8, _::binary>>) when c in 0x66E..0x6D5 and c != 0x670, do: true
  def rtl?(<<c::utf8, _::binary>>) when c in 0x6FA..0x8C7, do: true
  def rtl?(<<c::utf8, _::binary>>) when c in 0xFB1D..0xFDFB or c in 0xFE70..0xFEFC, do: true
  def rtl?(<<_::utf8, rest::binary>>), do: rtl?(rest)
  def rtl?(_), do: false

  # Whether most letters of a text are read from the right.
  def mostly_rtl?(text) do
    letters = @letter |> Regex.scan(text) |> length()
    letters > 0 and Enum.count(Regex.scan(@letter, text), fn [c] -> rtl?(c) end) * 2 > letters
  end

  # The text of a line, from runs with :text, :x, :width and :size.
  def text(runs) do
    runs = runs |> Enum.sort_by(& &1.x) |> attach_marks()

    runs =
      if mostly_rtl?(Enum.map_join(runs, & &1.text)),
        do: from_right(runs),
        else: reorder(runs, ~r/R(?:[RNSO]*R)?/, &from_right/1)

    runs |> spaced() |> IO.iodata_to_binary() |> plain_letters()
  end

  # Latin words and numbers inside keep their order.
  defp from_right(runs) do
    runs |> reorder(~r/L(?:[LNSO]*[LN])?|N+(?:SN+)*/, &Enum.reverse/1) |> Enum.reverse()
  end

  # Applies `fun` to the runs that each match covers. The regex sees one letter
  # for each run, its class.
  defp reorder(runs, regex, fun) do
    {done, rest, _at} =
      regex
      |> Regex.scan(Enum.map_join(runs, &class(&1.text)), return: :index)
      |> Enum.reduce({[], runs, 0}, fn [{from, length}], {done, rest, at} ->
        {before, rest} = Enum.split(rest, from - at)
        {matched, rest} = Enum.split(rest, length)
        {[fun.(matched), before | done], rest, from + length}
      end)

    Enum.concat(Enum.reverse([rest | done]))
  end

  defp class(text) do
    cond do
      rtl?(text) -> "R"
      text =~ @letter -> "L"
      text =~ ~r/\A\p{N}+\z/u -> "N"
      text =~ ~r/\A[.,:\/%+\-]\z/ -> "S"
      true -> "O"
    end
  end

  # Vowel signs are drawn over a letter and are written after it.
  defp attach_marks(runs) do
    {marks, letters} = Enum.split_with(runs, &(&1.text =~ ~r/\A\p{Mn}+\z/u))

    if marks == [] or letters == [] do
      runs
    else
      by_letter = Enum.group_by(marks, fn mark -> Enum.min_by(letters, &distance(&1, mark)) end)

      for letter <- letters do
        marks = by_letter |> Map.get(letter, []) |> Enum.map_join(& &1.text)
        %{letter | text: letter.text <> marks}
      end
    end
  end

  defp distance(a, b), do: abs(a.x + a.width / 2 - b.x - b.width / 2)

  defp spaced([first | rest]) do
    {text, _} =
      Enum.reduce(rest, {[first.text], first}, fn run, {text, last} ->
        gap = max(run.x - (last.x + last.width), last.x - (run.x + run.width))
        {[text, if(gap > run.size * 0.15, do: " ", else: ""), run.text], run}
      end)

    text
  end

  # Fonts have one glyph per shape of an Arabic letter, some with a code of its
  # own. Search and models expect the letter.
  defp plain_letters(text) do
    Regex.replace(~r/[\x{FB1D}-\x{FDFF}\x{FE70}-\x{FEFC}]+/u, text, &String.normalize(&1, :nfkc))
  end
end
