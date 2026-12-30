defmodule Undoc.ChunksTest do
  use ExUnit.Case, async: true

  defp texts(input, opts), do: input |> Undoc.chunks(opts) |> Enum.map(& &1.text)

  test "sections, with the headings and pages they are under" do
    body = String.duplicate("Some words. ", 5) |> String.trim()

    pages = ["# Report\n\n#{body}\n\n## Results\n\n#{body}", "", "#{body}\n\n# Notes\n\n#{body}"]

    assert Undoc.chunks(pages, max: 160) == [
             %{text: "# Report\n\n#{body}", headings: ["Report"], pages: 1..1},
             %{
               text: "## Results\n\n#{body}\n\n#{body}",
               headings: ["Report", "Results"],
               pages: 1..3
             },
             %{text: "# Notes\n\n#{body}", headings: ["Notes"], pages: 3..3}
           ]
  end

  test "short sections share a chunk, under the headings they have in common" do
    assert [%{text: text, headings: ["A"], pages: nil}] =
             Undoc.chunks("# A\n\n## B\n\nb\n\n## C\n\nc")

    assert text == "# A\n\n## B\n\nb\n\n## C\n\nc"
  end

  test "a paragraph that goes on in the next page is one" do
    assert [%{text: "It starts here\nand ends here.", pages: 1..2}] =
             Undoc.chunks(["It starts here", "and ends here."])

    assert [%{text: "It ends here.\n\nAnother."}] = Undoc.chunks(["It ends here.", "Another."])
  end

  test "each part of a table has the header, and of code the fences" do
    rows = for i <- 1..6, do: "| #{i} | row |"
    table = Enum.join(["| n | name |", "| --- | --- |" | rows], "\n")

    assert [first, second | _] = texts(table, max: 60)
    assert first == "| n | name |\n| --- | --- |\n| 1 | row |\n| 2 | row |"
    assert second == "| n | name |\n| --- | --- |\n| 3 | row |\n| 4 | row |"

    code = "```elixir\n# not a heading\n\none = 1\ntwo = 2\n```"
    assert [%{text: ^code, headings: []}] = Undoc.chunks(code)

    assert texts(code, max: 35) == [
             "```elixir\n# not a heading\n\n```",
             "```elixir\none = 1\ntwo = 2\n```"
           ]
  end

  test "nothing is over the limit or lost, wherever it has to be cut" do
    text = """
    # #{String.duplicate("title ", 10)}

    One sentence. Another one, which is quite a bit longer than that! 終わり。次の文。

    * item one
    * item two is long

    #{String.duplicate("x", 90)}

    | a | b |
    | --- | --- |
    | #{String.duplicate("long cell ", 10)} | é |
    """

    for max <- [1, 7, 20, 33, 80, 500] do
      texts = texts(text, max: max)
      # The heading is never cut.
      assert Enum.all?(texts, &(String.length(&1) <= max or &1 =~ ~r/\A# title/))

      letters = fn text -> String.replace(text, ~r/[\s|-]/u, "") end
      assert texts |> Enum.join() |> letters.() =~ letters.(String.duplicate("x", 90))

      if max < 500,
        do: assert(Enum.all?(~w(Another 終わり two é), &(letters.(Enum.join(texts)) =~ &1)))
    end
  end

  test "sizes can be tokens, and options are checked" do
    words = fn text -> text |> String.split() |> length() end

    assert texts("one two three four five", max: 2, size: words) == [
             "one two",
             "three four",
             "five"
           ]

    assert Undoc.chunks("") == []
    assert_raise ArgumentError, fn -> Undoc.chunks("a", max: 0) end
    assert_raise ArgumentError, fn -> Undoc.chunks("a", overlap: 1) end
  end

  test "tables as rows, with their headings and page" do
    pages = [
      "# Invoice\n\n| Item | **Price** |\n| --- | --- |\n| Tea \\| milk | 2.50 |\n| | 1.00 |",
      "Text\n\n## Notes\n\n| | |\n| --- | --- |\n| a\\_b | c |"
    ]

    assert Undoc.tables(pages) == [
             %{
               rows: [["Item", "Price"], ["Tea | milk", "2.50"], ["", "1.00"]],
               headings: ["Invoice"],
               page: 1
             },
             %{rows: [["", ""], ["a_b", "c"]], headings: ["Invoice", "Notes"], page: 2}
           ]

    assert [%{page: nil}, %{page: nil}] = Undoc.tables(Enum.join(pages, "\n\n"))
    assert Undoc.tables("No table | here") == []
  end
end
