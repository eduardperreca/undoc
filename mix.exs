defmodule Undoc.MixProject do
  use Mix.Project

  @version "0.14.0"
  @source_url "https://github.com/eduardperreca/undoc"

  def project do
    [
      app: :undoc,
      version: @version,
      elixir: "~> 1.18",
      deps: deps(),
      escript: [main_module: Undoc.CLI],
      dialyzer: [plt_local_path: "plts", plt_core_path: "plts"],
      description:
        "Convert PDF, Word, PowerPoint, Excel, OpenDocument, RTF, email, EPUB, HTML and more to Markdown. " <>
          "A pure Elixir port of Microsoft's MarkItDown: no Python, no NIFs.",
      package: [
        licenses: ["MIT"],
        links: %{"GitHub" => @source_url},
        files:
          ~w(lib priv/charsets.bin priv/cids.bin priv/LICENSE-Adobe.txt mix.exs README.md LICENSE CHANGELOG.md .formatter.exs)
      ],
      docs: [
        main: "Undoc",
        extras: [
          "README.md",
          "guides/getting_started.md",
          "guides/phoenix_uploads.md",
          "guides/rag.md",
          "guides/pdf.md",
          "guides/images.md",
          "guides/untrusted_files.md",
          "CHANGELOG.md"
        ],
        groups_for_extras: [Guides: ~r"guides/"],
        groups_for_modules: [Integrations: [Undoc.Arcana, Undoc.Jido]],
        source_url: @source_url,
        source_ref: "v#{@version}"
      ]
    ]
  end

  def application, do: [extra_applications: [:crypto]]

  defp deps do
    [
      {:floki, "~> 0.36"},
      # For Undoc.Jido. Apps without Jido don't get it.
      {:jido_action, "~> 2.5", optional: true},
      {:ex_doc, ">= 0.0.0", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end
end
