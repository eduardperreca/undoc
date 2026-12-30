defmodule Undoc.ArcanaTest do
  use ExUnit.Case, async: true

  test "slides are reported as byte ranges of the text, from a path or a binary" do
    path = "test/fixtures/test.pptx"
    assert {:ok, text, %{pages: pages}} = Undoc.Arcana.parse(path, layout: true)
    assert Undoc.Arcana.parse(File.read!(path), []) == {:ok, text, %{pages: pages}}

    assert Enum.map(pages, & &1.number) == Enum.to_list(1..6)

    for page <- pages do
      slide = binary_part(text, page.start, page.end - page.start)
      assert slide =~ ~r/\A<!-- Slide number: #{page.number} -->/
    end
  end

  @tag :tmp_dir
  test "a binary that is the path of a file", %{tmp_dir: dir} do
    secret = Path.join(dir, "secret.env")
    File.write!(secret, "KEY=1")
    assert {:error, %{reason: :unsupported_format}} = Undoc.Arcana.parse(secret, [])

    path = Path.expand("test/fixtures/test.xlsx")
    assert {:ok, ^path, _} = Undoc.Arcana.parse(path, binary: true)
  end

  test "files without pages, and errors" do
    assert {:ok, "## Sheet1" <> _} = Undoc.Arcana.parse("test/fixtures/test.xlsx", [])
    assert {:error, %Undoc.Error{}} = Undoc.Arcana.parse(<<0, 255>>, [])
  end
end
