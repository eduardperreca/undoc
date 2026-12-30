defmodule Undoc.JidoTest do
  use ExUnit.Case, async: true

  @fixtures Path.expand("../fixtures", __DIR__)

  defp read(params, context \\ %{allowed_file_roots: [@fixtures]}),
    do: Jido.Exec.run(Undoc.Jido, params, context, max_retries: 0, log_level: :emergency)

  test "reads a PDF with its tables" do
    assert {:ok, result} = read(%{path: "movie-theater-booking-2024.pdf"})
    assert %{part: 1, parts: 1, pages: nil} = result
    assert result.text =~ "| --- |"
  end

  @tag :tmp_dir
  test "reads a long document part by part, without losing any", %{tmp_dir: dir} do
    sections = for n <- 1..60, do: "# Section #{n}\n\n" <> String.duplicate("word#{n} ", 60)
    File.write!(Path.join(dir, "long.txt"), Enum.join(sections, "\n\n"))
    context = %{allowed_file_roots: [dir]}

    assert {:ok, %{parts: parts}} = read(%{path: "long.txt"}, context)
    # 28,000 characters: small sections share a part.
    assert parts in 3..5

    texts =
      for part <- 1..parts do
        assert {:ok, %{part: ^part, text: text}} = read(%{path: "long.txt", part: part}, context)
        assert String.length(text) <= 8_000
        text
      end

    all = Enum.join(texts, "\n")

    assert Regex.scan(~r/^# Section (\d+)$/m, all, capture: :all_but_first) ==
             Enum.map(1..60, &[to_string(&1)])

    assert {:error, error} = read(%{path: "long.txt", part: parts + 1}, context)
    assert Exception.message(error) =~ "there is no part #{parts + 1}"
  end

  test "says which slides a part comes from" do
    assert {:ok, %{pages: "1-" <> _, text: text}} = read(%{path: "test.pptx"})
    assert text =~ "| ColA | ColB |" or text =~ "AutoGen"
  end

  test "works as the tool of a model, which sends string keys" do
    tool = Undoc.Jido.to_tool()
    assert tool.name == "read_document"

    assert {:ok, json} =
             tool.function.(%{"path" => "test.docx", "part" => 1}, %{
               allowed_file_roots: [@fixtures]
             })

    assert %{"part" => 1, "text" => text, "pages" => nil} = Jason.decode!(json)
    assert text =~ "AutoGen"
  end

  @tag :tmp_dir
  test "takes CSV and the options of Undoc", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "a.csv"), "name,qty\npen,2")
    assert {:ok, %{text: text}} = read(%{path: "a.csv"}, %{allowed_file_roots: [dir]})
    assert text =~ "| pen | 2 |"

    context = %{allowed_file_roots: [@fixtures], undoc: [max_size: 10]}
    assert {:error, error} = read(%{path: "test.docx"}, context)
    assert Exception.message(error) =~ "max_size"
  end

  @tag :tmp_dir
  test "reads nothing outside of the allowed directories", %{tmp_dir: dir} do
    root = Path.join(dir, "root")
    File.mkdir!(root)
    secret = Path.join(dir, "secret.txt")
    File.write!(secret, "secret")
    File.write!(Path.join(root, "ok.txt"), "fine")
    File.ln_s!(secret, Path.join(root, "link.txt"))
    # A directory whose name only starts like the root.
    File.mkdir!(root <> "2")
    File.write!(Path.join(root <> "2", "x.txt"), "secret")
    context = %{allowed_file_roots: [root]}

    assert {:ok, %{text: "fine"}} = read(%{path: "ok.txt"}, context)
    assert {:ok, %{text: "fine"}} = read(%{path: Path.join(root, "ok.txt")}, context)

    for path <- ["../secret.txt", secret, "link.txt", root <> "2/x.txt", "missing.txt", "."] do
      assert {:error, error} = read(%{path: path}, context)
      assert Exception.message(error) =~ "document not found"
    end

    assert {:error, error} = read(%{path: secret}, %{})
    assert Exception.message(error) =~ "allowed_file_roots"
  end
end
