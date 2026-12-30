defmodule Undoc.Pdf.Bidi do
  @moduledoc false
  # A PDF places Hebrew and Arabic letters where they are seen, most often from
  # the left. This puts the runs of one line back in the order they are read.
  # It is the reverse of the Unicode bidirectional algorithm, simplified: the
  # direction of a line is the one most of its letters have.

  @letter ~r/\p{L}/u
  @pairs [{"(", ")"}, {"[", "]"}, {"{", "}"}]
  @mirrored Map.new(@pairs ++ Enum.map(@pairs, fn {open, close} -> {close, open} end))
  # Stands for a possible non-joiner until the language is known. Not a character.
  @joint "\uFFFE"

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

  # Persian writes a zero-width non-joiner inside words. Fonts have no glyph for
  # it, so it is often a space drawn over the letter before it. Justified Arabic
  # has such spaces too, that mean nothing: persian/1 decides.
  def non_joiners(runs) do
    letters = for run <- runs, rtl?(run.text), into: MapSet.new(), do: place(run)

    Enum.map(runs, fn run ->
      if run.text == " " and place(run) in letters,
        do: %{run | text: @joint, x: run.x - 0.01, width: 0},
        else: run
    end)
  end

  defp place(run), do: {round(run.x * 10), round(run.y * 10)}

  # Most files give brackets as they look, "(" on the left, and some as they are
  # written. Lines with one pair tell which: `votes` counts them for each kind, and
  # goes from page to page. This makes all brackets as they look.
  def brackets(runs, votes) do
    lines = runs |> Enum.group_by(&round(&1.y)) |> Map.values()
    lines = Enum.filter(lines, &mostly_rtl?(Enum.map_join(&1, fn run -> run.text end)))

    votes =
      for {open, _} = pair <- @pairs,
          into: %{},
          do: {open, Map.get(votes, open, 0) + written(lines, pair)}

    flipped = for {open, close} <- @pairs, votes[open] > 0, mark <- [open, close], do: mark
    ys = if flipped != [], do: MapSet.new(lines, &round(hd(&1).y)), else: MapSet.new()

    {Enum.map(runs, &if(&1.text in flipped and round(&1.y) in ys, do: mirror(&1), else: &1)),
     votes}
  end

  defp written(lines, {open, close}) do
    lines
    |> Enum.map(fn line ->
      marks = line |> Enum.filter(&(&1.text in [open, close])) |> Enum.sort_by(& &1.x)

      case Enum.map(marks, & &1.text) do
        [^close, ^open] -> 1
        [^open, ^close] -> -1
        _ -> 0
      end
    end)
    |> Enum.sum()
  end

  # The text of a line, from runs with :text, :x, :width and :size.
  def text(runs) do
    runs = runs |> Enum.sort_by(& &1.x) |> attach_marks() |> spaced()

    if mostly_rtl?(Enum.map_join(runs, & &1.text)) do
      runs |> from_right() |> Enum.map_join(& &1.text) |> plain_letters() |> close_brackets()
    else
      runs
      |> reorder(~r/R(?:[RNSOBE]*R)?/, &from_right/1)
      |> Enum.map_join(& &1.text)
      |> plain_letters()
    end
  end

  # A page can still have both kinds, such as ")1(" for the notes. Turns the short
  # pairs that are the wrong way round, and leaves "a) and (b)".
  @brackets ~r/\([^()]*\)|\)([^()]{1,6})\(|\)([^()]{1,40})\((?![^()]*\))/u

  defp close_brackets(text) do
    Regex.replace(@brackets, text, fn
      "(" <> _ = pair, _, _ -> pair
      _, short, "" -> "(" <> short <> ")"
      _, "", long -> "(" <> long <> ")"
    end)
  end

  # Latin words and numbers inside keep their order.
  defp from_right(runs) do
    runs
    |> Enum.map(&mirror/1)
    |> reorder(
      ~r/L(?:(?:[LNSO]|B[LNSO]*E)*(?:[LN]|B[LNSO]*E))?|N+(?:SN+)*/,
      fn latin -> latin |> Enum.map(&mirror/1) |> Enum.reverse() end
    )
    |> Enum.reverse()
  end

  defp mirror(run), do: %{run | text: Map.get(@mirrored, run.text, run.text)}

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
      text =~ ~r/\A[.,:\/%+\-،٫٬]\z/u -> "S"
      text in ["(", "[", "{"] -> "B"
      text in [")", "]", "}"] -> "E"
      true -> "O"
    end
  end

  # Vowel signs are drawn over a letter and are written after it.
  defp attach_marks(runs) do
    {marks, letters} = Enum.split_with(runs, &(&1.text =~ ~r/\A\p{Mn}+\z/u))

    if marks == [] or letters == [] do
      runs
    else
      by_letter =
        letters
        |> Enum.uniq_by(&middle/1)
        |> nearest(marks)
        |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

      for letter <- letters do
        marks =
          by_letter |> Map.get(letter, []) |> Enum.sort_by(& &1.x) |> Enum.map_join(& &1.text)

        %{letter | text: letter.text <> marks}
      end
    end
  end

  # The letter nearest to each mark, as [{letter, mark}], in one pass from the left.
  defp nearest(letters, marks) do
    {pairs, _} =
      marks
      |> Enum.sort_by(&middle/1)
      |> Enum.map_reduce(Enum.sort_by(letters, &middle/1), fn mark, letters ->
        [letter | _] = letters = skip_to(letters, middle(mark))
        {{letter, mark}, letters}
      end)

    pairs
  end

  defp skip_to([a, b | rest] = letters, at) do
    if abs(middle(b) - at) < abs(middle(a) - at), do: skip_to([b | rest], at), else: letters
  end

  defp skip_to(letters, _at), do: letters

  defp middle(run), do: run.x + run.width / 2

  # Adds the spaces that are only a gap, while the runs are still as they look.
  defp spaced([first | rest]) do
    {runs, _} =
      Enum.reduce(rest, {[first], first}, fn run, {runs, last} ->
        gap? = run.x - (last.x + last.width) > run.size * 0.15
        {if(gap?, do: [run, %{run | text: " "} | runs], else: [run | runs]), run}
      end)

    Enum.reverse(runs)
  end

  # Fonts have one glyph per shape of an Arabic letter, some with a code of its
  # own. Search and models expect the letter.
  defp plain_letters(text) do
    Regex.replace(~r/[\x{FB1D}-\x{FDFF}\x{FE70}-\x{FEFC}]+/u, text, &String.normalize(&1, :nfkc))
  end

  # Persian and Arabic have different characters for the same shapes, and a font
  # that draws both with one glyph names only one: "١" for "۱", "ھ" for "ه". In a
  # Persian document they are the Persian ones. Other languages with these letters
  # are left alone.
  def persian(pages) do
    if Enum.any?(pages, &(&1 =~ ~r/[\x{0600}-\x{06FF}]/u)),
      do: persian_pages(pages),
      else: Enum.map(pages, &String.replace(&1, @joint, ""))
  end

  defp persian_pages(pages) do
    count = fn regex -> pages |> Enum.map(&length(Regex.scan(regex, &1))) |> Enum.sum() end
    persian = count.(~r/[پچژگکی]/u)

    if persian > 4 * count.(~r/[يكةى]/u) and persian > 20 * count.(~r/[ٹڈڑںےڕڵێۆەېړڼۍټډښږڅځ]/u),
      do: Enum.map(pages, &persian_letters/1),
      else: Enum.map(pages, &String.replace(&1, @joint, ""))
  end

  defp persian_letters(text) do
    text =
      Regex.replace(~r/#{@joint}+(?=(\s?))/u, text, fn _, space ->
        if space == "", do: "\u200C", else: ""
      end)

    text = String.replace(text, "ھ", "ه")
    text = Regex.replace(~r/[٠-٩]/u, text, fn <<c::utf8>> -> <<c - 0x660 + 0x6F0::utf8>> end)
    # A comma between digits, three at a time, separates thousands.
    String.replace(text, ~r/(?<=[۰-۹])،(?=[۰-۹]{3}(?![۰-۹]))/u, "٬")
  end
end
