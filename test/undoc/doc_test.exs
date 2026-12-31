defmodule Undoc.DocTest do
  use ExUnit.Case, async: true

  defp fixture(name), do: Undoc.convert_file!("test/fixtures/word97_#{name}.doc")

  # A file with `text` and a table of `pieces`, as {characters, where its text starts}.
  defp doc(text, pieces, opts \\ []) do
    {positions, total} = Enum.map_reduce(pieces, 0, fn {n, _}, at -> {at, at + n} end)

    plex = [
      for(at <- positions ++ [total], do: <<at::little-32>>),
      for({_, at} <- pieces, do: <<0::16, 2048 + at::little-32, 0::16>>)
    ]

    plex = IO.iodata_to_binary(plex)
    table = pad(<<2, byte_size(plex)::little-32, plex::binary>>)

    header =
      <<0xA5EC::little-16, opts[:version] || 193::little-16, 0::48,
        opts[:flags] || 0x200::little-16, 0::unit(8)-size(64), total::little-32,
        0::unit(8)-size(338), 0::little-32, byte_size(table)::little-32>>

    word = pad(header <> :binary.copy(<<0>>, 2048 - byte_size(header)) <> text)
    ole([{"WordDocument", word}, {"1Table", table}])
  end

  defp pad(binary) do
    size = max(byte_size(binary), 4096)
    binary <> :binary.copy(<<0>>, size - byte_size(binary) + rem(512 - rem(size, 512), 512))
  end

  # The container: a table of sectors, the names, and the streams one after the other.
  defp ole(streams) do
    sectors = 1 + Enum.sum(for {_, data} <- streams, do: div(byte_size(data), 512))
    tables = div(sectors, 127) + 1

    sizes = [1 | for({_, data} <- streams, do: div(byte_size(data), 512))]
    starts = sizes |> Enum.scan(tables, &+/2) |> then(&[tables | Enum.drop(&1, -1)])
    chains = for {start, n} <- Enum.zip(starts, sizes), do: chain(start, n)

    own = :binary.copy(<<0xFFFFFFFD::little-32>>, tables)
    fat = IO.iodata_to_binary([own | chains])
    fat = fat <> :binary.copy(<<0xFF>>, tables * 512 - byte_size(fat))

    numbers =
      for i <- 0..108, into: "", do: <<if(i < tables, do: i, else: 0xFFFFFFFF)::little-32>>

    entry = fn name, type, start, size, right, child ->
      utf16 = :unicode.characters_to_binary(name, :utf8, {:utf16, :little})

      <<utf16::binary, 0::unit(8)-size(64 - byte_size(utf16)), byte_size(utf16) + 2::little-16,
        type, 1, 0xFFFFFFFF::little-32, right::little-32, child::little-32, 0::288,
        start::little-32, size::little-32, 0::32>>
    end

    [{a, one}, {b, two}] = streams
    [directory, first, second] = starts

    names =
      entry.("Root Entry", 5, 0xFFFFFFFE, 0, 0xFFFFFFFF, 1) <>
        entry.(a, 2, first, byte_size(one), 2, 0xFFFFFFFF) <>
        entry.(b, 2, second, byte_size(two), 0xFFFFFFFF, 0xFFFFFFFF) <> <<0::1024>>

    <<0xD0CF11E0A1B11AE1::64, 0::128, 0x3E::little-16, 3::little-16, 0xFFFE::little-16,
      9::little-16, 6::little-16, 0::80, tables::little-32, directory::little-32, 0::32,
      4096::little-32, 0xFFFFFFFE::little-32, 0::32, 0xFFFFFFFE::little-32, 0::32,
      numbers::binary, fat::binary, names::binary, one::binary, two::binary>>
  end

  defp chain(start, n),
    do: for(i <- 1..n, do: <<if(i == n, do: 0xFFFFFFFE, else: start + i)::little-32>>)

  test "headings and lists" do
    text = fixture("lists")
    assert "# Heading Level 1\n\nThis document has different lists in it" <> _ = text
    assert text =~ "1. Ordered list 1\n2. OL 2\n3. OL 3\n\nNow"
    assert text =~ "* ML 1:2\n  * ML 2:1\n  * ML 2:2\n  * ML 2:3\n    * ML 3:1\n      * ML 4:1"
    assert text =~ "2. OL 2\n   1. OL 2.1\n   2. OL 2.2\n      1. OL 2.2.1\n"
  end

  test "tables" do
    assert fixture("innertable") ==
             "| A | B | C |\n| --- | --- | --- |\n| D | E 1 2 3 4 F | G |\n| H | I | J |"

    assert fixture("table-merges") ==
             "| **A** |  |  | **B** |  |\n| --- | --- | --- | --- | --- |\n" <>
               "| C | D | E |  | F |\n|  | G | H |  | I J |\n| K |  |  |  |  |"
  end

  test "links, notes and letters of the font Symbol" do
    assert fixture("hyperlink") =~
             "Before text; [Hyperlink text](http://testuri.org/); after text"

    assert fixture("footnote") == "Test text[^1][^2]\n\n[^1]: TestFootnote\n\n[^2]: TestEndnote"
    assert fixture("symbol") =~ "111\u00A0μg.h/mL (AUC) and 15 μg/mL (Cmax)."
  end

  test "pieces in another order, signs and fields" do
    text =
      "world\r" <>
        "Hello {" <>
        <<0x13>> <>
        " REF a " <> <<0x14, "result", 0x15>> <> "} caf\xE9 \\ " <> <<0x1E, 0x1F, 1, 11>>

    n = byte_size(text) - 6
    # Bit 30 says that a character is one byte, at half of the number.
    one = &(0x40000000 + 2 * (2048 + &1) - 2048)

    assert Undoc.convert!(doc(text, [{n, one.(6)}, {6, one.(0)}])) ==
             "Hello {result} café \\ -\nworld"

    wide = :unicode.characters_to_binary("При 😀\r", :utf8, {:utf16, :little})
    assert Undoc.convert!(doc(wide, [{div(byte_size(wide), 2), 0}])) == "При 😀"

    # A field that never ends takes no more than its paragraph.
    assert Undoc.convert!(doc("a\x13 b\rc\r", [{7, one.(0)}])) == "a\n\nc"
  end

  test "files that can't be read, and small ones that ask for a lot" do
    assert {:error, %{reason: :encrypted}} = Undoc.convert(doc("a", [{1, 0}], flags: 0x300))
    # Word 95.
    assert {:error, %{reason: :unsupported_format}} =
             Undoc.convert(doc("a", [{1, 0}], version: 104))

    many = doc(String.duplicate("a", 100_000), List.duplicate({50_000, 0}, 10_000))
    assert {:error, %{reason: :too_large}} = Undoc.convert(many)
  end

  test "metadata" do
    assert {:ok, %{title: _, created_at: %DateTime{}}} =
             Undoc.metadata(File.read!("test/fixtures/word97_lists.doc"))
  end
end
